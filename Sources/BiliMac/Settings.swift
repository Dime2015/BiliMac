import Foundation
import SwiftUI
import VideoToolbox
#if os(macOS)
import AppKit
#endif

enum CodecPref: String, CaseIterable, Identifiable {
    case auto, hevc, avc, av1
    var id: String { rawValue }
    var label: String {
        switch self {
        case .auto: return L("自动（优先硬解）")
        case .hevc: return "HEVC / H.265"
        case .avc: return "AVC / H.264"
        case .av1: return "AV1"
        }
    }

    /// Codec prefixes in order of preference.
    var order: [String] {
        let hevcHW = VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)
        let av1HW = VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)
        switch self {
        case .auto:
            // AV1 is the smallest stream for the same picture; use it whenever it's decoded in hardware (M3 and later).
            var o: [String] = []
            if av1HW { o += ["av01"] }
            if hevcHW { o += ["hvc1", "hev1"] }
            o += ["avc1"]
            if !hevcHW { o += ["hvc1", "hev1"] }
            if !av1HW { o += ["av01"] }
            return o
        case .hevc: return ["hvc1", "hev1", "avc1", "av01"]
        case .avc: return ["avc1", "hvc1", "hev1", "av01"]
        case .av1: return ["av01", "hvc1", "hev1", "avc1"]
        }
    }
}

/// Where the player's controls and info live.
enum ChromeLayout: String, CaseIterable, Identifiable {
    case outside, overlay
    var id: String { rawValue }
}

/// How the info strip above the video behaves.
enum InfoOverlayMode: String, CaseIterable, Identifiable {
    case always, auto, off
    var id: String { rawValue }
    var label: String {
        switch self {
        case .always: return L("一直显示")
        case .auto: return L("自动隐藏")
        case .off: return L("不显示")
        }
    }
}

/// Light / dark / follow the system. The player itself always stays dark.
enum AppAppearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var label: String {
        switch self {
        case .system: return L("跟随系统")
        case .light: return L("浅色")
        case .dark: return L("深色")
        }
    }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    @MainActor func apply() {
        #if os(macOS)
        switch self {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
        #elseif os(iOS)
        let style: UIUserInterfaceStyle
        switch self {
        case .system: style = .unspecified
        case .light: style = .light
        case .dark: style = .dark
        }
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            for window in scene.windows {
                window.overrideUserInterfaceStyle = style
            }
        }
        #endif
    }
}

/// How bright HDR / Dolby Vision video may get next to the rest of the screen.
enum HDRBrightness: String, CaseIterable, Identifiable {
    /// Soft in a window, full in 应用内全屏 / 屏幕全屏.
    case auto, full, soft, sdr
    var id: String { rawValue }
    var label: String {
        switch self {
        case .auto: return L("自动")
        case .full: return L("完整")
        case .soft: return L("柔和")
        case .sdr: return L("转成 SDR")
        }
    }
}

/// Which audio track to play when a video has more than the standard AAC ones.
enum AudioPref: String, CaseIterable, Identifiable {
    /// Hi-Res 无损 (FLAC) first, then 杜比全景声.
    case hiRes, dolby, standard
    var id: String { rawValue }
    var label: String {
        switch self {
        case .hiRes: return L("Hi-Res 无损优先")
        case .dolby: return L("杜比全景声优先")
        case .standard: return L("标准")
        }
    }
}

/// Danmaku-density heat curve above the progress bar (YouTube "most replayed" style).
enum HeatMode: String, CaseIterable, Identifiable {
    case hover, always, off
    var id: String { rawValue }
    var label: String {
        switch self {
        case .hover: return Platform.isIOS ? L("显示控件时") : L("悬停时显示")
        case .always: return L("一直显示")
        case .off: return L("不显示")
        }
    }
}

/// iPhone home & discovery feed card layout density.
enum PhoneFeedLayout: String, CaseIterable, Identifiable {
    case twoColumn, singleColumn
    var id: String { rawValue }
    var label: String {
        switch self {
        case .twoColumn: return L("双列紧凑")
        case .singleColumn: return L("单列大图")
        }
    }
}

/// Maximum video quality when playing on cellular data (iPhone / cellular iPad).
enum CellularQualityCap: String, CaseIterable, Identifiable {
    case unlimited, p1080, p720, p480
    var id: String { rawValue }
    var label: String {
        switch self {
        case .unlimited: return L("不限画质")
        case .p1080: return L("最高 1080P")
        case .p720: return L("最高 720P")
        case .p480: return L("最高 480P")
        }
    }
    var maxQn: Int? {
        switch self {
        case .unlimited: return nil
        case .p1080: return 80
        case .p720: return 64
        case .p480: return 32
        }
    }
}

struct DisplayAudioProfile: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    /// User-friendly display label, e.g. "Studio Display"
    var displayName: String
    /// External pixel resolution to match, e.g. "5120×2880" (empty = any resolution)
    var resolution: String
    /// Optional wired audio port keyword to distinguish same-resolution monitors, e.g. "Studio Display"
    var hardwarePortKeyword: String = ""
    /// Target AirPlay speaker name hint (used to detect if already connected), e.g. "HomePod"
    var targetSpeakerName: String
    /// Apple Shortcuts name that switches playback destination to this HomePod
    var shortcutName: String
    /// Automatically run the shortcut once when this display connects
    var autoRunOnConnect: Bool = true
}

/// Global quality strategy: an ordered list; each video plays the first entry it actually has.
enum QualityPreset: String, CaseIterable, Identifiable {
    case max, hd, saver
    var id: String { rawValue }
    var label: String {
        switch self {
        case .max: return L("极致")
        case .hd: return L("高清")
        case .saver: return L("省流")
        }
    }
    var detail: String {
        switch self {
        case .max: return L("大会员画质优先：4K，其次 1080P 高码率")
        case .hd: return L("最高到 1080P，优先高码率")
        case .saver: return L("720P 及以下，适合流量受限的网络")
        }
    }
    /// 4K first, then 1080P 高码率 (112) *before* 1080P60 (116) — bitrate over frame rate.
    func order(hdr: Bool) -> [Int] {
        let base: [Int]
        switch self {
        case .max: base = [120, 112, 116, 80, 74, 64, 32, 16]
        case .hd: base = [112, 116, 80, 74, 64, 32, 16]
        case .saver: base = [64, 32, 16]
        }
        return hdr && self == .max ? [126, 125] + base : base
    }
}

final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    private let d = UserDefaults.standard

    // 线路
    @Published var cdnNode: CDNNode { didSet { d.set(cdnNode.rawValue, forKey: "cdnNode") } }
    // 播放
    @Published var qualityPreset: QualityPreset { didSet { d.set(qualityPreset.rawValue, forKey: "qualityPreset") } }
    @Published var preferHDR: Bool { didSet { d.set(preferHDR, forKey: "preferHDR") } }
    @Published var hdrBrightness: HDRBrightness { didSet { d.set(hdrBrightness.rawValue, forKey: "hdrBrightness") } }
    /// Play Dolby Vision profile 8 like the official client: the HLG / HDR10 base layer without the
    /// Dolby dynamic metadata (brighter); off lets macOS map it to the display with the metadata.
    @Published var dolbyVisionOfficial: Bool { didSet { d.set(dolbyVisionOfficial, forKey: "dolbyVisionOfficial") } }
    /// Step down one entry in the order when playback keeps stalling.
    @Published var autoDowngrade: Bool { didSet { d.set(autoDowngrade, forKey: "autoDowngrade") } }
    var qualityOrder: [Int] { qualityPreset.order(hdr: preferHDR) }
    @Published var codec: CodecPref { didSet { d.set(codec.rawValue, forKey: "codec") } }
    @Published var resumePlayback: Bool { didSet { d.set(resumePlayback, forKey: "resumePlayback") } }
    /// 播放时不休眠: keep the display on while something plays (see KeepAwake).
    @Published var keepAwake: Bool { didSet { d.set(keepAwake, forKey: "keepAwake"); KeepAwake.shared.settingChanged() } }
    @Published var reportHistory: Bool { didSet { d.set(reportHistory, forKey: "reportHistory") } }
    /// 首页「推荐」from the phone app's feed, once authorized (see AppFeedAuth); falls back to the web feed.
    @Published var appFeed: Bool { didSet { d.set(appFeed, forKey: "appFeed") } }
    /// Filters out completed / bounced / over-exposed / disliked videos from 首页「推荐」.
    @Published var smartFeedFilter: Bool { didSet { d.set(smartFeedFilter, forKey: "smartFeedFilter") } }
    @Published var featuredAutoNext: Bool { didSet { d.set(featuredAutoNext, forKey: "featuredAutoNext") } }
    @Published var detailAutoNext: Bool { didSet { d.set(detailAutoNext, forKey: "detailAutoNext") } }
    @Published var volume: Float { didSet { d.set(volume, forKey: "volume") } }
    // 弹幕
    @Published var danmakuOn: Bool { didSet { d.set(danmakuOn, forKey: "danmakuOn") } }
    @Published var danmakuOpacity: Double { didSet { d.set(danmakuOpacity, forKey: "danmakuOpacity") } }
    @Published var danmakuScale: Double { didSet { d.set(danmakuScale, forKey: "danmakuScale") } }
    @Published var danmakuSpeed: Double { didSet { d.set(danmakuSpeed, forKey: "danmakuSpeed") } }
    @Published var danmakuArea: Double { didSet { d.set(danmakuArea, forKey: "danmakuArea") } }
    // 弹幕屏蔽 (like the official player's 屏蔽设定)
    @Published var danmakuBlockScroll: Bool { didSet { d.set(danmakuBlockScroll, forKey: "danmakuBlockScroll") } }
    @Published var danmakuBlockTop: Bool { didSet { d.set(danmakuBlockTop, forKey: "danmakuBlockTop") } }
    @Published var danmakuBlockBottom: Bool { didSet { d.set(danmakuBlockBottom, forKey: "danmakuBlockBottom") } }
    @Published var danmakuBlockColor: Bool { didSet { d.set(danmakuBlockColor, forKey: "danmakuBlockColor") } }
    /// 屏蔽等级 0–10: hide danmaku whose weight is below this (0 = off).
    @Published var danmakuLevel: Int { didSet { d.set(danmakuLevel, forKey: "danmakuLevel") } }
    /// 防挡弹幕: leave people in the picture uncovered.
    @Published var danmakuAvoidPeople: Bool { didSet { d.set(danmakuAvoidPeople, forKey: "danmakuAvoidPeople") } }
    /// 互动弹幕: show the creator's polls and ratings over the picture.
    @Published var showInteractive: Bool { didSet { d.set(showInteractive, forKey: "showInteractive") } }
    /// Rules: plain keyword, "/regex/", or "u:<sender hash>".
    @Published var danmakuBlocklist: [String] { didSet { d.set(danmakuBlocklist, forKey: "danmakuBlocklist") } }
    // 显示
    @Published var showStats: Bool { didSet { d.set(showStats, forKey: "showStats") } }
    @Published var showFeaturedInfo: Bool { didSet { d.set(showFeaturedInfo, forKey: "showFeaturedInfo") } }
    /// outside: bars above/below the picture, always visible. overlay: on the picture, auto-hiding.
    @Published var chromeLayout: ChromeLayout { didSet { d.set(chromeLayout.rawValue, forKey: "chromeLayout") } }
    @Published var infoOverlay: InfoOverlayMode { didSet { d.set(infoOverlay.rawValue, forKey: "infoOverlay") } }
    @Published var heatMode: HeatMode { didSet { d.set(heatMode.rawValue, forKey: "heatMode") } }
    // 音效
    @Published var audioPref: AudioPref { didSet { d.set(audioPref.rawValue, forKey: "audioPref") } }
    @Published var audioLoudness: Bool { didSet { d.set(audioLoudness, forKey: "audioLoudness") } }
    @Published var audioVoice: Bool { didSet { d.set(audioVoice, forKey: "audioVoice") } }
    /// 画质增强 (super resolution) when the picture is shown larger than the source.
    @Published var superResolution: Bool { didSet { d.set(superResolution, forKey: "superResolution") } }
    @Published var appearance: AppAppearance {
        didSet {
            d.set(appearance.rawValue, forKey: "appearance")
            let a = appearance
            Task { @MainActor in a.apply() }
        }
    }
    /// 精选 / video page: icon rail slides in from the left edge instead of staying put.
    @Published var railAutoHide: Bool { didSet { d.set(railAutoHide, forKey: "railAutoHide") } }
    /// Double-click on the video: false = 应用内全屏, true = 屏幕全屏.
    @Published var doubleClickScreenFull: Bool { didSet { d.set(doubleClickScreenFull, forKey: "doubleClickScreenFull") } }
    /// Where downloads are saved (default: the Downloads folder).
    @Published var downloadFolder: URL { didSet { d.set(downloadFolder.path, forKey: "downloadFolder") } }
    // iPadOS 外接显示器与后台
    @Published var externalDisplayNativeStream: Bool {
        didSet {
            d.set(externalDisplayNativeStream, forKey: "externalDisplayNativeStream")
            #if os(iOS)
            Task { @MainActor in ExternalDisplayManager.shared.send(.nativeStreamSettingChanged(externalDisplayNativeStream)) }
            #endif
        }
    }
    @Published var backgroundAudio: Bool { didSet { d.set(backgroundAudio, forKey: "backgroundAudio") } }
    @Published var autoPiP: Bool {
        didSet {
            d.set(autoPiP, forKey: "autoPiP")
            #if os(iOS)
            Task { @MainActor in PiPManager.shared.updateAutoPiP() }
            #endif
        }
    }
    @Published var displayAudioProfiles: [DisplayAudioProfile] {
        didSet {
            if let encoded = try? JSONEncoder().encode(displayAudioProfiles) {
                d.set(encoded, forKey: "displayAudioProfiles")
            }
        }
    }
    // iPhone 布局与移动网络策略
    @Published var phoneFeedLayout: PhoneFeedLayout { didSet { d.set(phoneFeedLayout.rawValue, forKey: "phoneFeedLayout") } }
    @Published var cellularQualityCap: CellularQualityCap { didSet { d.set(cellularQualityCap.rawValue, forKey: "cellularQualityCap") } }
    @Published var wifiOnlyDownload: Bool { didSet { d.set(wifiOnlyDownload, forKey: "wifiOnlyDownload") } }

    private init() {
        let d = UserDefaults.standard
        // One-time copy of settings from the pre-release bundle id.
        if !d.bool(forKey: "migratedFromLocal"), let old = d.persistentDomain(forName: "local.bilimac") {
            for (k, v) in old where !k.hasPrefix("NS") { d.set(v, forKey: k) }
        }
        d.set(true, forKey: "migratedFromLocal")
        func b(_ k: String, _ def: Bool) -> Bool { d.object(forKey: k) == nil ? def : d.bool(forKey: k) }
        func n(_ k: String, _ def: Double) -> Double { d.object(forKey: k) == nil ? def : d.double(forKey: k) }
        #if os(macOS)
        downloadFolder = d.string(forKey: "downloadFolder").map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        #else
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let defaultFolder = docs.appendingPathComponent("Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: defaultFolder, withIntermediateDirectories: true)
        downloadFolder = defaultFolder
        #endif
        cdnNode = CDNNode(rawValue: d.string(forKey: "cdnNode") ?? "") ?? .auto
        qualityPreset = QualityPreset(rawValue: d.string(forKey: "qualityPreset") ?? "") ?? .max
        preferHDR = b("preferHDR", false)
        // 1.1.x defaulted to 自动 (soft in a window); the default is now 完整, like the official client.
        if !d.bool(forKey: "migratedHDRFull") {
            if d.string(forKey: "hdrBrightness") == HDRBrightness.auto.rawValue { d.removeObject(forKey: "hdrBrightness") }
            d.set(true, forKey: "migratedHDRFull")
        }
        hdrBrightness = HDRBrightness(rawValue: d.string(forKey: "hdrBrightness") ?? "") ?? .full
        dolbyVisionOfficial = b("dolbyVisionOfficial", true)
        autoDowngrade = b("autoDowngrade", true)
        codec = CodecPref(rawValue: d.string(forKey: "codec") ?? "") ?? .auto
        resumePlayback = b("resumePlayback", true)
        keepAwake = b("keepAwake", true)
        reportHistory = b("reportHistory", true)
        appFeed = b("appFeed", true)
        smartFeedFilter = b("smartFeedFilter", true)
        featuredAutoNext = b("featuredAutoNext", true)
        detailAutoNext = b("detailAutoNext", false)
        volume = Float(n("volume", 1))
        danmakuOn = b("danmakuOn", true)
        danmakuOpacity = n("danmakuOpacity", 0.85)
        danmakuScale = n("danmakuScale", 1)
        danmakuSpeed = n("danmakuSpeed", 1)
        danmakuArea = n("danmakuArea", 0.5)
        // Older builds had one switch for top + bottom.
        let fixedOn = b("danmakuTopBottom", true)
        danmakuBlockScroll = b("danmakuBlockScroll", false)
        danmakuBlockTop = b("danmakuBlockTop", !fixedOn)
        danmakuBlockBottom = b("danmakuBlockBottom", !fixedOn)
        danmakuBlockColor = b("danmakuBlockColor", false)
        danmakuLevel = d.object(forKey: "danmakuLevel") == nil ? 0 : d.integer(forKey: "danmakuLevel")
        danmakuBlocklist = d.stringArray(forKey: "danmakuBlocklist") ?? []
        danmakuAvoidPeople = b("danmakuAvoidPeople", true)
        showInteractive = b("showInteractive", true)
        showStats = b("showStats", false)
        showFeaturedInfo = b("showFeaturedInfo", true)
        #if os(iOS)
        chromeLayout = ChromeLayout(rawValue: d.string(forKey: "chromeLayout") ?? "") ?? .overlay
        #else
        chromeLayout = ChromeLayout(rawValue: d.string(forKey: "chromeLayout") ?? "") ?? .outside
        #endif
        infoOverlay = InfoOverlayMode(rawValue: d.string(forKey: "infoOverlay") ?? "") ?? .auto
        heatMode = HeatMode(rawValue: d.string(forKey: "heatMode") ?? "") ?? .hover
        audioLoudness = b("audioLoudness", false)
        audioPref = AudioPref(rawValue: d.string(forKey: "audioPref") ?? "") ?? .hiRes
        audioVoice = b("audioVoice", false)
        superResolution = b("superResolution", false)
        appearance = AppAppearance(rawValue: d.string(forKey: "appearance") ?? "") ?? .dark
        railAutoHide = b("railAutoHide", !Platform.isIOS)
        doubleClickScreenFull = b("doubleClickScreenFull", false)
        externalDisplayNativeStream = b("externalDisplayNativeStream", true)
        backgroundAudio = b("backgroundAudio", true)
        autoPiP = b("autoPiP", true)
        if let profileData = d.data(forKey: "displayAudioProfiles"),
           let decoded = try? JSONDecoder().decode([DisplayAudioProfile].self, from: profileData) {
            displayAudioProfiles = decoded
        } else {
            displayAudioProfiles = []
        }
        phoneFeedLayout = PhoneFeedLayout(rawValue: d.string(forKey: "phoneFeedLayout") ?? "") ?? .twoColumn
        cellularQualityCap = CellularQualityCap(rawValue: d.string(forKey: "cellularQualityCap") ?? "") ?? .p1080
        wifiOnlyDownload = b("wifiOnlyDownload", true)
    }
}

extension AppSettings {
    /// Asks for a folder to save downloads in; nil if cancelled.
    @MainActor static func chooseDownloadFolder() -> URL? {
        #if os(macOS)
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        p.allowsMultipleSelection = false
        p.prompt = L("选择")
        p.message = L("下载的视频和音频保存在这里")
        p.directoryURL = shared.downloadFolder
        guard p.runModal() == .OK, let url = p.url else { return nil }
        shared.downloadFolder = url
        return url
        #else
        return nil
        #endif
    }

    /// The download folder as people know it: "下载" rather than /Users/…/Downloads. Worked out from the path:
    /// asking the file system for the display name touches the folder, and for Downloads that alone made macOS ask
    /// the person for access.
    var downloadFolderName: String {
        #if os(iOS)
        return L("文件 · BiliMac")
        #else
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        if downloadFolder.standardizedFileURL.path == downloads.standardizedFileURL.path { return L("下载") }
        return downloadFolder.lastPathComponent
        #endif
    }
}
