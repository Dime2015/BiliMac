import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import SwiftUI
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

let browserUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36"
let biliReferer = "https://www.bilibili.com/"

/// Debug / screenshot switches (environment variables).
enum Env {
    private static let e = ProcessInfo.processInfo.environment
    /// Lists, recommendations and search run signed-out (nothing personal on screen); only play URLs use the login.
    static let demo = e["BILIMAC_DEMO"] != nil
    /// Start on a page: featured | settings | dynamics | downloads | search:<q> | video:<BV…>[:<cid>]
    static let route = e["BILIMAC_ROUTE"]
    /// Keep player chrome visible.
    static let pinChrome = e["BILIMAC_PIN_CHROME"] != nil
    /// Pretend the pointer hovers the progress bar at this fraction (screenshots / checks), e.g. 0.4.
    static let scrubHover = e["BILIMAC_SCRUB_HOVER"].flatMap(Double.init)
    /// Start the first video paused at this many seconds (screenshots / A-B checks of one frame).
    static let startAt = e["BILIMAC_START"].flatMap(Double.init)
    /// Open the player's danmaku panel on launch (screenshots / checks).
    static let openDanmakuPanel = e["BILIMAC_DANMAKU_PANEL"] != nil
    /// Open UP 主主页 on a tab: videos | collections (screenshots / checks).
    static let spaceTab = e["BILIMAC_SPACE_TAB"]
    /// Benchmarks: show the window without activating the app, so the Mac stays usable while one runs.
    static let benchQuiet = e["BILIMAC_BENCH_QUIET"] != nil
    /// Start each stream with spoiled CDN URLs, to check the refresh: `deadline` (already past, refreshed before
    /// the first request) or `sig` (a bad signature: every host answers 403, refreshed after that).
    static let testExpired = e["BILIMAC_TEST_EXPIRED"]
    /// Start a download on launch, to check one end to end:
    /// `BV…,<both|audio|video>,<qn or 0 for best>,<AVC|HEVC|AV1>,<mp4|mov|m4a|mp3>[,flac|dolby],<folder>`.
    static let testDownload = e["BILIMAC_TEST_DOWNLOAD"]
    /// Start every player muted (background checks that have to play).
    static let mute = e["BILIMAC_MUTE"] != nil
    /// Play without an audio track at all (start-up timings that shouldn't depend on the Mac's audio output).
    static let noAudio = e["BILIMAC_NOAUDIO"] != nil
    /// Window content size, e.g. 1440x900.
    static let windowSize: CGSize? = e["BILIMAC_WINDOW"].flatMap { s in
        let p = s.split(separator: "x").compactMap { Double($0) }
        return p.count == 2 ? CGSize(width: p[0], height: p[1]) : nil
    }
}

// MARK: - Localization (zh-Hans is the development language; keys are the Chinese strings)

func L(_ key: String) -> String { NSLocalizedString(key, comment: "") }

/// Localized format string; arguments are already-formatted strings (translations may reorder with %1$@).
func Lf(_ key: String, _ args: String...) -> String {
    String(format: L(key), arguments: args.map { $0 as CVarArg })
}

enum AppLanguage {
    /// The language the UI is actually running in.
    static let current: String = Bundle.main.preferredLocalizations.first ?? "zh-Hans"
    static var isEnglish: Bool { current.hasPrefix("en") }

    /// "" = follow the system.
    static let choices: [(String, String)] = [("", "跟随系统 / System"), ("zh-Hans", "简体中文"), ("en", "English"), ("ja", "日本語")]
    static var override: String { (UserDefaults.standard.array(forKey: "AppleLanguages") as? [String])?.first.flatMap { code in
        choices.first { !$0.0.isEmpty && code.hasPrefix($0.0) }?.0 } ?? "" }
    private(set) static var pendingRestart = false

    static func set(_ code: String) {
        if code.isEmpty { UserDefaults.standard.removeObject(forKey: "AppleLanguages") }
        else { UserDefaults.standard.set([code], forKey: "AppleLanguages") }
        pendingRestart = true
    }

    static func relaunch() {
        #if os(macOS)
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: cfg) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
        #elseif os(iOS)
        if let u = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(u)
        }
        #endif
    }
}

/// Runs main-actor code from a callback AppKit or Foundation makes on the main thread outside any Swift task: a
/// Timer, a display link, KVO or a notification delivered on the main queue, an event monitor, an app-delegate method.
///
/// Use this, not `MainActor.assumeIsolated`. That asks the Swift runtime which executor is current, and the runtime
/// answers from a per-thread record of the job it is running. On macOS 27 that record is sometimes left behind on the
/// main thread, pointing at a job long gone, and assumeIsolated crashed reading it (EXC_BAD_ACCESS at 0x1e in
/// swift_task_isMainExecutorImpl, from timers in AudioFollower and PlayerController, seconds or minutes into a run).
/// Here the operating system says whether this is the main thread, and on the main thread outside a task the code
/// that runs is main-actor code. The body then runs exactly as assumeIsolated runs it once its check passes.
func onMainThread<T>(_ body: @MainActor () throws -> T) rethrows -> T {
    precondition(Thread.isMainThread, "onMainThread called off the main thread")
    return try withoutActuallyEscaping(body) { (fn: @escaping @MainActor () throws -> T) throws -> T in
        try unsafeBitCast(fn, to: (() throws -> T).self)()
    }
}

func log(_ s: String) {
    let t = String(format: "%.3f", Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 1000))
    FileHandle.standardError.write("[\(t)] \(s)\n".data(using: .utf8)!)
}

/// A task or request that was cancelled rather than one that failed.
func isCancellation(_ error: Error) -> Bool {
    error is CancellationError || (error as? URLError)?.code == .cancelled
}

struct APIError: Error, CustomStringConvertible, LocalizedError {
    let description: String
    var errorDescription: String? { description }
}

// MARK: - Loose JSON access

typealias JSON = [String: Any]

extension Dictionary where Key == String, Value == Any {
    func int(_ k: String) -> Int? {
        if let n = self[k] as? NSNumber { return n.intValue }
        if let s = self[k] as? String { return Int(s) }
        return nil
    }
    func double(_ k: String) -> Double? {
        if let n = self[k] as? NSNumber { return n.doubleValue }
        if let s = self[k] as? String { return Double(s) }
        return nil
    }
    func str(_ k: String) -> String? {
        if let s = self[k] as? String { return s }
        if let n = self[k] as? NSNumber { return n.stringValue }
        return nil
    }
    func bool(_ k: String) -> Bool? {
        if let b = self[k] as? Bool { return b }
        if let n = self[k] as? NSNumber { return n.intValue != 0 }
        return nil
    }
    func obj(_ k: String) -> JSON? { self[k] as? JSON }
    func arr(_ k: String) -> [JSON] { self[k] as? [JSON] ?? [] }
}

func imageURL(_ s: String?) -> URL? {
    guard var s, !s.isEmpty else { return nil }
    if s.hasPrefix("//") { s = "https:" + s }
    if s.hasPrefix("http://") { s = "https://" + s.dropFirst(7) }
    return URL(string: s)
}

/// bilibili image CDN can resize on the fly; keeps grids light.
func thumbnail(_ u: URL?, width: Int) -> URL? {
    guard let u, u.host?.hasSuffix("hdslb.com") == true, !u.path.contains("@") else { return u }
    return URL(string: u.absoluteString + "@\(width)w_\(width * 9 / 16)h_1c.webp")
}

/// Square CDN resize for UP主 avatars.
func avatarThumbnail(_ u: URL?, size: Int) -> URL? {
    guard let u, u.host?.hasSuffix("hdslb.com") == true, !u.path.contains("@") else { return u }
    return URL(string: u.absoluteString + "@\(size)w_\(size)h_1c.webp")
}

/// The words inside bilibili's <em class="keyword"> marks in a search result title.
func keywordHighlights(_ s: String) -> [String] {
    guard s.contains("<em") else { return [] }
    let re = try! NSRegularExpression(pattern: #"<em class="keyword">(.*?)</em>"#)
    return re.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap { m in
        Range(m.range(at: 1), in: s).map { plainTitle(String(s[$0])) }
    }.filter { !$0.isEmpty }
}

func plainTitle(_ s: String) -> String {
    var t = s.replacingOccurrences(of: "<em class=\"keyword\">", with: "").replacingOccurrences(of: "</em>", with: "")
    for (a, b) in [("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'")] {
        t = t.replacingOccurrences(of: a, with: b)
    }
    return t
}

// MARK: - Formatting

func formatCount(_ n: Int?) -> String {
    guard let n else { return "-" }
    if AppLanguage.isEnglish {
        if n >= 1_000_000_000 { return String(format: "%.1fB", Double(n) / 1e9) }
        if n >= 1_000_000 { return String(format: "%.1fM", Double(n) / 1e6) }
        if n >= 10_000 { return String(format: "%.1fK", Double(n) / 1e3) }
        return "\(n)"
    }
    // 万 / 亿 (Japanese uses 万 / 億 via the translation).
    if n >= 100_000_000 { return String(format: L("%.1f亿"), Double(n) / 1e8) }
    if n >= 10000 { return String(format: L("%.1f万"), Double(n) / 1e4) }
    return "\(n)"
}

func formatDuration(_ s: Int?) -> String {
    guard let s, s >= 0 else { return "" }
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%02d:%02d", s / 60, s % 60)
}

func formatTime(_ secs: Double) -> String {
    guard secs.isFinite, secs >= 0 else { return "00:00" }
    return formatDuration(Int(secs))
}

/// "137:7" / "1:02:03" → seconds (search results use this format).
func parseDurationText(_ s: String?) -> Int? {
    guard let s else { return nil }
    let parts = s.split(separator: ":").compactMap { Int($0) }
    guard !parts.isEmpty else { return nil }
    return parts.reduce(0) { $0 * 60 + $1 }
}

func formatRelativeDate(_ d: Date?) -> String {
    guard let d else { return "" }
    let secs = Date().timeIntervalSince(d)
    if secs < 60 { return L("刚刚") }
    if secs < 3600 { return Lf("%@分钟前", "\(Int(secs / 60))") }
    if secs < 86400 { return Lf("%@小时前", "\(Int(secs / 3600))") }
    if secs < 86400 * 2 { return L("昨天") }
    let f = Calendar.current.isDate(d, equalTo: Date(), toGranularity: .year) ? relativeDateThisYear : relativeDateOlder
    return f.string(from: d)
}

// Made once: comment and card rows format dates while they lay out.
private let relativeDateThisYear: DateFormatter = { let f = DateFormatter(); f.dateFormat = "M-d"; return f }()
private let relativeDateOlder: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-M-d"; return f }()

func formatBitrate(_ bps: Double) -> String {
    if bps <= 0 { return "-" }
    if bps >= 1e6 { return String(format: "%.2f Mbps", bps / 1e6) }
    return String(format: "%.0f kbps", bps / 1e3)
}

func formatBytes(_ b: Int) -> String {
    let d = Double(b)
    if d >= 1_073_741_824 { return String(format: "%.2f GB", d / 1_073_741_824) }
    if d >= 1_048_576 { return String(format: "%.1f MB", d / 1_048_576) }
    return String(format: "%.0f KB", d / 1024)
}

// MARK: - Theme

enum Theme {
    static let pink = Color(red: 0.984, green: 0.447, blue: 0.6)        // #FB7299
    static let blue = Color(red: 0.0, green: 0.682, blue: 0.925)        // #00AEEC
    static let corner: CGFloat = 10
}

// MARK: - Image cache

/// Wraps a periodic TimelineView so ticks run ONLY when `active` is true (zero wakeups when hidden or paused).
struct ActiveTimeline<Content: View>: View {
    let active: Bool
    let interval: TimeInterval
    @ViewBuilder let content: () -> Content

    var body: some View {
        if active {
            TimelineView(.periodic(from: .now, by: interval)) { _ in content() }
        } else {
            content()
        }
    }
}

final class ImageCache {
    static let shared = ImageCache()
    private let cache = NSCache<NSURL, PlatformImage>()
    private let cgCache = NSCache<NSURL, CGImage>()
    private let blurredCache = NSCache<NSString, PlatformImage>()
    private static let blurContext = CIContext(options: [.cacheIntermediates: false])
    private let lock = NSLock()
    private var inflight: [URL: Task<PlatformImage?, Never>] = [:]
    private var inflightCG: [URL: Task<CGImage?, Never>] = [:]
    private var prefetchTasks: [URL: Task<Void, Never>] = [:]
    private var prefetchQueue: [URL] = []
    private var prefetchQueued: Set<URL> = []
    private var prefetchMaxPixels: [URL: Int] = [:]
    private static let maxConcurrentPrefetches = 6
    #if os(iOS)
    private var memoryToken: NSObjectProtocol?
    #endif
    private let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.urlCache = URLCache(memoryCapacity: Platform.isIOS ? 24 << 20 : 32 << 20,
                              diskCapacity: Platform.isIOS ? 160 << 20 : 256 << 20)
        c.requestCachePolicy = .returnCacheDataElseLoad
        c.httpMaximumConnectionsPerHost = 12
        return URLSession(configuration: c)
    }()

    init() {
        #if os(iOS)
        cache.totalCostLimit = 80 << 20
        cgCache.totalCostLimit = 80 << 20
        blurredCache.totalCostLimit = 16 << 20
        memoryToken = NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: nil) { [weak self] _ in
            self?.cache.removeAllObjects()
            self?.cgCache.removeAllObjects()
            self?.blurredCache.removeAllObjects()
        }
        #else
        cache.totalCostLimit = 200 << 20
        cgCache.totalCostLimit = 200 << 20
        blurredCache.totalCostLimit = 24 << 20
        #endif
    }

    func cached(_ url: URL) -> PlatformImage? { cache.object(forKey: url as NSURL) }

    var diskUsageBytes: Int {
        session.configuration.urlCache?.currentDiskUsage ?? 0
    }

    func clearAllCaches() {
        cache.removeAllObjects()
        cgCache.removeAllObjects()
        blurredCache.removeAllObjects()
        session.configuration.urlCache?.removeAllCachedResponses()
    }

    func cachedCGImage(_ url: URL) -> CGImage? {
        if let cg = cgCache.object(forKey: url as NSURL) { return cg }
        if let cg = cache.object(forKey: url as NSURL)?.platformCGImage {
            let cost = cg.bytesPerRow * cg.height
            cgCache.setObject(cg, forKey: url as NSURL, cost: cost)
            return cg
        }
        return nil
    }

    func cachedImage(for url: URL?) -> PlatformImage? { url.flatMap { cached($0) } }

    func cachedBlurred(_ url: URL, radius: CGFloat = 18) -> PlatformImage? {
        blurredCache.object(forKey: "\(url.absoluteString)#blur\(Int(radius))" as NSString)
    }

    func load(_ url: URL) async -> PlatformImage? {
        if let i = cached(url) { return i }
        if let cg = cgCache.object(forKey: url as NSURL) {
            let img = PlatformImage.fromCGImage(cg)
            cache.setObject(img, forKey: url as NSURL, cost: cg.bytesPerRow * cg.height)
            return img
        }
        let existing: Task<PlatformImage?, Never> = lock.withLock {
            if let t = inflight[url] { return t }
            let t = Task<PlatformImage?, Never> { [self] in
                defer {
                    self.lock.withLock { self.inflight[url] = nil }
                }
                var r = URLRequest(url: url)
                r.setValue(browserUA, forHTTPHeaderField: "User-Agent")
                r.setValue(biliReferer, forHTTPHeaderField: "Referer")
                guard let (data, _) = try? await self.session.data(for: r) else { return nil }
                // Decode now, off the main thread; lazy decoding would happen while drawing on main.
                let decoded: PlatformImage? = await Task.detached(priority: .utility) {
                    PlatformImage.decodedFromData(data)
                }.value
                guard let img = decoded else { return nil }
                let cg = img.platformCGImage
                let cost = cg.map { $0.bytesPerRow * $0.height } ?? (data.count * 4)
                self.cache.setObject(img, forKey: url as NSURL, cost: cost)
                if let cg {
                    self.cgCache.setObject(cg, forKey: url as NSURL, cost: cost)
                }
                return img
            }
            inflight[url] = t
            return t
        }
        return await existing.value
    }

    func loadCGImage(_ url: URL, maxPixelSize: Int = 640) async -> CGImage? {
        if let cg = cachedCGImage(url) { return cg }
        let existing: Task<CGImage?, Never> = lock.withLock {
            if let t = inflightCG[url] { return t }
            let t = Task<CGImage?, Never> { [self] in
                defer {
                    self.lock.withLock { self.inflightCG[url] = nil }
                }
                var r = URLRequest(url: url)
                r.setValue(browserUA, forHTTPHeaderField: "User-Agent")
                r.setValue(biliReferer, forHTTPHeaderField: "Referer")
                guard let (data, _) = try? await self.session.data(for: r) else { return nil }
                let decoded: CGImage? = await Task.detached(priority: .userInitiated) {
                    PlatformImage.decodedCGImage(from: data, maxPixelSize: maxPixelSize)
                }.value
                guard let cg = decoded else { return nil }
                let cost = cg.bytesPerRow * cg.height
                self.cgCache.setObject(cg, forKey: url as NSURL, cost: cost)
                let img = PlatformImage.fromCGImage(cg)
                self.cache.setObject(img, forKey: url as NSURL, cost: cost)
                return cg
            }
            inflightCG[url] = t
            return t
        }
        return await existing.value
    }

    func prefetch(_ urls: [URL], maxPixelSize: Int = 640) {
        lock.withLock {
            for url in urls {
                if cgCache.object(forKey: url as NSURL) != nil { continue }
                if inflightCG[url] != nil || prefetchTasks[url] != nil || prefetchQueued.contains(url) { continue }
                prefetchQueue.append(url)
                prefetchQueued.insert(url)
                prefetchMaxPixels[url] = maxPixelSize
            }
            pumpPrefetchLocked()
        }
    }

    func cancelPrefetch(_ urls: Set<URL>) {
        guard !urls.isEmpty else { return }
        lock.withLock {
            if !prefetchQueue.isEmpty {
                prefetchQueue.removeAll { urls.contains($0) }
            }
            for u in urls {
                prefetchQueued.remove(u)
                prefetchMaxPixels.removeValue(forKey: u)
                prefetchTasks.removeValue(forKey: u)?.cancel()
            }
            pumpPrefetchLocked()
        }
    }

    private func pumpPrefetchLocked() {
        while prefetchTasks.count < Self.maxConcurrentPrefetches, !prefetchQueue.isEmpty {
            let url = prefetchQueue.removeFirst()
            prefetchQueued.remove(url)
            let px = prefetchMaxPixels.removeValue(forKey: url) ?? 640
            if cgCache.object(forKey: url as NSURL) != nil || inflightCG[url] != nil { continue }
            let task = Task<Void, Never>(priority: .utility) { [self] in
                defer {
                    self.lock.withLock {
                        self.prefetchTasks[url] = nil
                        self.pumpPrefetchLocked()
                    }
                }
                guard !Task.isCancelled else { return }
                _ = await self.loadCGImage(url, maxPixelSize: px)
            }
            prefetchTasks[url] = task
        }
    }

    /// Pre-blurs a small thumbnail once off the main thread so full-screen cards/remotes never run live GPU blur passes.
    func loadBlurred(_ url: URL, radius: CGFloat = 18) async -> PlatformImage? {
        let key = "\(url.absoluteString)#blur\(Int(radius))" as NSString
        if let hit = blurredCache.object(forKey: key) { return hit }
        let thumbURL = thumbnail(url, width: 160) ?? url
        guard let srcImg = await load(thumbURL), let cg = srcImg.platformCGImage else { return nil }
        let blurred: PlatformImage? = await Task.detached(priority: .utility) {
            let ci = CIImage(cgImage: cg)
            let extent = ci.extent
            let clamped = ci.clampedToExtent()
            let blur = CIFilter.gaussianBlur()
            blur.inputImage = clamped
            blur.radius = Float(radius)
            guard let out = blur.outputImage?.cropped(to: extent),
                  let rendered = Self.blurContext.createCGImage(out, from: extent) else { return nil }
            return PlatformImage.fromCGImage(rendered)
        }.value
        guard let blurred else { return nil }
        let cost = blurred.platformCGImage.map { $0.bytesPerRow * $0.height } ?? 163_840
        blurredCache.setObject(blurred, forKey: key, cost: cost)
        return blurred
    }
}

/// Static pre-blurred artwork backdrop without per-frame live CoreAnimation Gaussian blur overdraw.
struct BlurredRemoteBackdrop: View {
    let url: URL?
    var radius: CGFloat = 18
    @State private var image: PlatformImage?

    init(url: URL?, radius: CGFloat = 18) {
        self.url = url
        self.radius = radius
        _image = State(initialValue: url.flatMap { ImageCache.shared.cachedBlurred($0, radius: radius) })
    }

    var body: some View {
        Group {
            if let image {
                Image(platformImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .transition(.opacity)
            } else {
                Color.clear
            }
        }
        .task(id: url) {
            guard let url else { image = nil; return }
            if let hit = ImageCache.shared.cachedBlurred(url, radius: radius) {
                if image !== hit { image = hit }
                return
            }
            let blurred = await ImageCache.shared.loadBlurred(url, radius: radius)
            withAnimation(.easeOut(duration: 0.25)) { image = blurred }
        }
    }
}

struct RemoteImage: View {
    let url: URL?
    var contentMode: ContentMode = .fill
    var showPlaceholder: Bool = true
    @State private var image: PlatformImage?

    init(url: URL?, contentMode: ContentMode = .fill, showPlaceholder: Bool = true) {
        self.url = url
        self.contentMode = contentMode
        self.showPlaceholder = showPlaceholder
        _image = State(initialValue: url.flatMap { ImageCache.shared.cached($0) })
    }

    var body: some View {
        ZStack {
            if showPlaceholder {
                Rectangle().fill(Color.secondary.opacity(0.12))
            }
            if let image {
                Image(platformImage: image).resizable().aspectRatio(contentMode: contentMode)
                    .transition(.opacity)
            }
        }
        .task(id: url) {
            guard let url else { image = nil; return }
            if let i = ImageCache.shared.cached(url) { if image !== i { image = i }; return }
            let i = await ImageCache.shared.load(url)
            if ScrollActivity.active {
                image = i
            } else {
                withAnimation(.easeOut(duration: 0.25)) { image = i }
            }
        }
    }
}

struct Avatar: View {
    let url: URL?
    var size: CGFloat = 32
    var body: some View {
        RemoteImage(url: avatarThumbnail(url, size: Int(size * 2)))
            .frame(width: size, height: size)
            .clipShape(Circle())
            .overlay(Circle().strokeBorder(.primary.opacity(0.08)))
    }
}

struct TimeoutError: Error, LocalizedError { var errorDescription: String? { "timed out" } }

/// Runs `work`, giving up after `seconds`.
func withTimeout<T: Sendable>(seconds: Double, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { g in
        g.addTask { try await work() }
        g.addTask { try await Task.sleep(for: .seconds(seconds)); throw TimeoutError() }
        defer { g.cancelAll() }
        return try await g.next()!
    }
}
