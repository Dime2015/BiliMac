import CoreImage
import SwiftUI
#if canImport(BiliMacState)
import BiliMacState
#endif

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: alpha)
    }
}

/// Dark: Spotify-style black and greys. Light: soft bilibili pinks with bilibili's text greys.
extension Theme {
    static let ground = Color.dyn(0x000000, 0xF3E3E9)
    static let panel = Color.dyn(0x121212, 0xFFFAFB)
    static let elevated = Color.dyn(0x1F1F1F, 0xFBEEF2)
    static let raised = Color.dyn(0x242424, 0xF8E4EB)
    static let chip = Color.dyn(0x2A2A2A, 0xF5E3EA)
    static let line = Color.dyn(0x535353, 0xE7D0D9)
    static let text = Color.dyn(0xFFFFFF, 0x18191C)
    static let text2 = Color.dyn(0xB3B3B3, 0x61666D)
    static let text3 = Color.dyn(0x7A7A7A, 0x9499A0)
    /// Secondary line under a title (owner · plays).
    static let meta = Color.dyn(0xA7A7A7, 0x7D828A)
    static let menu = Color.dyn(0x282828, 0xFFFFFF)
    static let menuHover = Color.dyn(0x3E3E3E, 0xFCE8EF)
    static let rowHover = Color.dyn(0x1A1A1A, 0xFBEDF2)
    /// Filled main buttons and selected chips: white on dark, pink on light; and what goes on them.
    static let primary = Color.dyn(0xFFFFFF, 0xFB7299)
    static let onPrimary = Color.dyn(0x000000, 0xFFFFFF)
    /// Text and icons on a pink fill.
    static let onPink = Color.dyn(0x000000, 0xFFFFFF)
    /// Round buttons floating over imagery.
    static let floatingButton = Color.dyn(0x000000, 0xFFFFFF, darkAlpha: 0.55, lightAlpha: 0.85)
    static let shadow = Color.dyn(0x000000, 0x6B2A40, darkAlpha: 0.55, lightAlpha: 0.16)
    static let defaultTint = Color.dyn(0x5B2A43, 0xF7D3E0)
    static let mono = Font.system(size: 11, weight: .medium, design: .monospaced)

    /// Header tint from a cover's average colour: deep in dark mode, a pale wash in light mode.
    static func tint(hue h: CGFloat, saturation s: CGFloat) -> Color {
        Color.dyn(PlatformColor(hue: h, saturation: min(max(s * 1.25, 0.25), 0.62), brightness: 0.36, alpha: 1),
            PlatformColor(hue: h, saturation: min(max(s * 0.55, 0.12), 0.28), brightness: 0.97, alpha: 1))
    }
    static func tint(hex dark: UInt32, light: UInt32) -> Color { Color.dyn(dark, light) }
}

// MARK: - Cover colour (Spotify-style header tint)

@MainActor
final class TintCache {
    static let shared = TintCache()
    private var cache: [URL: Color] = [:]
    nonisolated private static let ctx = CIContext(options: [.workingColorSpace: NSNull()])

    func tint(for url: URL?) async -> Color? {
        guard let url else { return nil }
        if let c = cache[url] { return c }
        guard let img = await ImageCache.shared.load(thumbnail(url, width: 160) ?? url),
              let cg = img.platformCGImage else { return nil }
        let hs: (h: CGFloat, s: CGFloat)? = await Task.detached(priority: .utility) {
            let ci = CIImage(cgImage: cg)
            guard let f = CIFilter(name: "CIAreaAverage", parameters: [kCIInputImageKey: ci, kCIInputExtentKey: CIVector(cgRect: ci.extent)]),
                  let out = f.outputImage else { return nil }
            var px = [UInt8](repeating: 0, count: 4)
            Self.ctx.render(out, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
            let pc = PlatformColor(red: CGFloat(px[0]) / 255, green: CGFloat(px[1]) / 255, blue: CGFloat(px[2]) / 255, alpha: 1)
            return pc.srgbHueSaturation
        }.value
        guard let hs else { return nil }
        let c = Theme.tint(hue: hs.h, saturation: hs.s)
        if cache.count > 120 { cache.removeAll() }
        cache[url] = c
        return c
    }
}

/// Panel with the tinted top fade used by the home and video pages.
struct TintedPanel<Content: View>: View {
    var tint: Color = Theme.defaultTint
    var height: CGFloat = 340
    @ViewBuilder var content: () -> Content
    var body: some View {
        #if os(iOS)
        content()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background {
                ZStack(alignment: .top) {
                    Theme.panel.ignoresSafeArea()
                    LinearGradient(colors: [tint, tint.opacity(0)], startPoint: .top, endPoint: .bottom)
                        .frame(height: height + 80)
                        .animation(.easeOut(duration: 0.6), value: tint)
                        .ignoresSafeArea(edges: .top)
                }
            }
        #else
        ZStack(alignment: .top) {
            Theme.panel
            LinearGradient(colors: [tint, tint.opacity(0)], startPoint: .top, endPoint: .bottom)
                .frame(height: height)
                .animation(.easeOut(duration: 0.6), value: tint)
            content()
        }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        #endif
    }
}

// MARK: - Buttons

struct CircleIconButton: View {
    let icon: String
    var label: String
    var size: CGFloat = 34
    var enabled = true
    var action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: size * 0.42, weight: .bold))
                .foregroundStyle(enabled ? Theme.text : Theme.text3)
                .frame(width: size, height: size)
                .background(Theme.floatingButton.opacity(hover && enabled ? 1 : 0.85), in: Circle())
                .touchHitTarget(44)
        }
        .buttonStyle(.pressable)
        .disabled(!enabled)
        .onHover { hover = $0 }
        .help(label)
        .accessibilityLabel(label)
    }
}

struct ChipButton: View {
    let title: String
    let selected: Bool
    var style: ChipStyle = .pink
    var action: () -> Void
    enum ChipStyle { case pink, white }
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? Theme.onPrimary : Theme.text)
                .padding(.horizontal, 13).padding(.vertical, 6)
                .background(selected ? (style == .pink ? Theme.pink : Theme.primary) : Theme.text.opacity(hover ? 0.12 : 0.07), in: Capsule())
        }
        .buttonStyle(.pressable)
        .onHover { hover = $0 }
    }
}

struct PillButton: View {
    let title: String
    var icon: String?
    var filled = false
    var tint: Color = Theme.pink
    var action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                if let icon { Image(systemName: icon).font(.system(size: 14, weight: .semibold)) }
                Text(title).font(.system(size: 13.5, weight: filled ? .bold : .medium)).monospacedDigit()
            }
            .foregroundStyle(filled ? Theme.onPrimary : Theme.text)
            .padding(.horizontal, 18)
            .frame(height: 40)
            .background(filled ? tint.opacity(hover ? 0.9 : 1) : Theme.text.opacity(hover ? 0.06 : 0), in: Capsule())
            .overlay(Capsule().strokeBorder(filled ? .clear : (hover ? Theme.text : Theme.line), lineWidth: 1))
            .scaleEffect(hover ? 1.03 : 1)
        }
        .buttonStyle(.pressable)
        .onHover { h in withAnimation(Motion.pop) { hover = h } }
    }
}

/// Pink switch from the settings design.
struct PinkToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 16) {
                configuration.label.frame(maxWidth: .infinity, alignment: .leading)
                ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                    Capsule().fill(configuration.isOn ? Theme.pink : Theme.line).frame(width: 40, height: 22)
                    Circle().fill(configuration.isOn ? Theme.onPrimary : Theme.panel).frame(width: 16, height: 16).padding(3)
                }
                .animation(.easeOut(duration: 0.15), value: configuration.isOn)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
    }
}

struct DropdownLabel: View {
    let text: String
    var body: some View {
        HStack(spacing: 10) {
            Text(text).font(.system(size: 13.5))
            Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold))
        }
        .foregroundStyle(Theme.text)
        .padding(.horizontal, 12)
        .frame(height: 34)
        .background(Theme.chip, in: RoundedRectangle(cornerRadius: 6))
    }
}

// MARK: - Covers & cards

struct Cover: View {
    let url: URL?
    var width = 480
    var radius: CGFloat = 6
    var body: some View {
        Color.clear
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay(RemoteImage(url: thumbnail(url, width: width)))
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

struct DurationBadge: View {
    let seconds: Int?
    /// Sits 6pt in from the cover's corner; on a cover rounder than 10pt, pass cover radius − 6.
    var radius: CGFloat = 4
    var body: some View {
        if let s = seconds, s > 0 {
            Text(formatDuration(s))
                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                .foregroundStyle(.white)
                .padding(.horizontal, 5).padding(.vertical, 1)
                .background(.black.opacity(0.62), in: RoundedRectangle(cornerRadius: radius))
                .padding(6)
        }
    }
}

struct ProgressLine: View {
    let card: VideoCard
    var body: some View {
        if let p = card.progress, let d = card.duration, d > 0, p != 0 {
            let frac = p < 0 ? 1.0 : min(1.0, max(0.0, CGFloat(p) / CGFloat(d)))
            Rectangle()
                .fill(Theme.pink)
                .scaleEffect(x: frac, y: 1, anchor: .leading)
                .frame(maxWidth: .infinity)
                .frame(height: 3)
                .clipped()
        }
    }
}

/// Grid card: cover with shadow, hover reveals a pink play button.
/// A channel name that opens the creator's page. Works inside a card's button: the tap is the name's own.
struct OwnerLink: View {
    let name: String
    let mid: Int?
    var font: Font = .system(size: 12.5)
    var color: Color = Theme.meta
    var hoverColor: Color = Theme.text
    /// On iPadOS cards use single-intent video open + sibling ··· menu, so nested channel taps are opt-in only.
    var allowTapOnIOS: Bool = false
    @State private var hover = false

    var body: some View {
        #if os(iOS)
        let clickable = allowTapOnIOS && (mid ?? 0) > 0 && !name.isEmpty
        #else
        let clickable = (mid ?? 0) > 0 && !name.isEmpty
        #endif
        if clickable, let mid {
            // Its own button: nested in a card's button, the inner one takes the click.
            Button { AppModel.shared.go(.space(mid)) } label: {
                Text(name)
                    .font(font)
                    .foregroundStyle(hover ? hoverColor : color)
                    .underline(hover)
                    .lineLimit(1)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            #if os(macOS)
            .onHover { inside in
                hover = inside
                if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() }
            }
            #endif
            .help(L("查看 UP 主主页"))
        } else {
            Text(name).font(font).foregroundStyle(color).lineLimit(1)
        }
    }
}

/// Deterministic circular UP主 avatar for video cards (loads CDN thumbnail or renders crisp monogram fallback).
struct CardOwnerAvatar: View {
    let url: URL?
    let name: String
    var size: CGFloat = 20

    private static let fallbackColors: [UInt32] = [
        0x5B6EE1, 0x3D8B8B, 0x8F56A3, 0xC86D51, 0x4E8068, 0x9E5A78, 0x4B77A8,
    ]

    private var fallbackColor: Color {
        var h = 0
        for u in name.unicodeScalars { h = h &* 31 &+ Int(u.value) }
        return Color(hex: Self.fallbackColors[abs(h) % Self.fallbackColors.count])
    }

    private var initial: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(trimmed.prefix(1)).uppercased()
    }

    var body: some View {
        Group {
            if let url {
                RemoteImage(url: avatarThumbnail(url, size: Int(size * 2)))
                    .background(fallbackColor.opacity(0.25))
            } else {
                fallbackColor
                    .overlay {
                        if !initial.isEmpty {
                            Text(initial)
                                .font(.system(size: size * 0.52, weight: .bold))
                                .foregroundStyle(.white)
                        }
                    }
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(Theme.text.opacity(0.10), lineWidth: 0.5))
    }
}

struct ShelfCard: View {
    let card: VideoCard
    /// 排行榜 position, shown before the channel.
    var rank: Int? = nil
    var removeAction: ((VideoCard) -> Void)? = nil
    var showDislike: Bool = false
    var compactPhone: Bool = false
    var onOpen: (() -> Void)? = nil
    @State private var hover = false
    #if os(iOS)
    @State private var heroAnchor = HeroAnchorRef()
    #endif

    private func performOpen() {
        if let onOpen {
            onOpen()
        } else {
            #if os(iOS)
            HeroTransitionCoordinator.shared.openWithHero(card: card, sourceAnchor: heroAnchor, sourceRadius: 14, app: AppModel.shared)
            #else
            AppModel.shared.open(card)
            #endif
        }
    }

    var body: some View {
        #if os(iOS)
        if compactPhone {
            compactPhoneBody
        } else {
            standardIOSBody
        }
        #else
        VStack(alignment: .leading, spacing: 10) {
            Cover(url: card.cover, width: 560)
                .overlay(alignment: .topTrailing) {
                    if let badge = card.badge, !badge.isEmpty {
                        Text(badge)
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Theme.pink, in: RoundedRectangle(cornerRadius: 4))
                            .padding(6)
                    }
                }
                .overlay(alignment: .bottomTrailing) { DurationBadge(seconds: card.duration) }
                .overlay(alignment: .bottom) { ProgressLine(card: card) }
                .overlay(alignment: .bottomTrailing) {
                    if hover {
                        Image(systemName: "play.fill")
                            .font(.system(size: 17))
                            .foregroundStyle(Theme.onPrimary)
                            .frame(width: 44, height: 44)
                            .background(Theme.pink, in: Circle())
                            .shadow(color: Theme.shadow, radius: 8, y: 4)
                            .padding(.trailing, 8).padding(.bottom, 26)
                            .transition(.scale(scale: 0.55).combined(with: .opacity).combined(with: .offset(y: 6)))
                    }
                }
                // Shadow only while lifted: always-on shadows on every cover make page switches and scrolling heavy.
                .shadow(color: hover ? Theme.shadow : .clear, radius: hover ? 16 : 0, y: hover ? 10 : 0)
                .offset(y: hover ? -3 : 0)
            Group {
                if card.highlights.isEmpty {
                    Text(card.title)
                } else {
                    Text(highlightedTitle)
                }
            }
                .font(.system(size: 14, weight: .bold))
                .lineLimit(2)
                .lineSpacing(2)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, minHeight: 38, alignment: .topLeading)
                .foregroundStyle(Theme.text)
            // [rank · ] avatar · channel (a link) · reason · plays · date
            HStack(spacing: 0) {
                if let rank { Text("No.\(rank) · ").fixedSize() }
                if !card.owner.isEmpty {
                    CardOwnerAvatar(url: card.ownerFace, name: card.owner, size: 18)
                        .padding(.trailing, 6)
                }
                OwnerLink(name: card.owner, mid: card.ownerMid).layoutPriority(1)
                if let tail = styleOneTail { Text((card.owner.isEmpty ? "" : " · ") + tail).lineLimit(1) }
            }
            .font(.system(size: 12.5))
            .foregroundStyle(Theme.meta)
            .lineLimit(1)
        }
        .padding(10)
        // Concentric with the cover inside: its r6 plus the 10pt padding.
        .background(hover ? Theme.elevated : .clear, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .contentShape(Rectangle())
        .cardHover($hover)
        #endif
    }

    #if os(iOS)
    private var compactPhoneBody: some View {
        VStack(alignment: .leading, spacing: 5) {
            Button {
                performOpen()
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    Cover(url: card.cover, width: 480, radius: 10)
                        .overlay(alignment: .topLeading) {
                            if let rank {
                                Text("No.\(rank)")
                                    .font(.system(size: 10, weight: .black, design: .rounded))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(rank <= 3 ? Theme.pink : .black.opacity(0.68), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                    .padding(6)
                            }
                        }
                        .overlay(alignment: .topTrailing) {
                            if let badge = card.badge, !badge.isEmpty {
                                Text(badge)
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 5).padding(.vertical, 2)
                                    .background(Theme.pink, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                    .padding(6)
                            }
                        }
                        .overlay(alignment: .bottom) {
                            LinearGradient(colors: [.clear, .black.opacity(0.72)], startPoint: .top, endPoint: .bottom)
                                .frame(height: 30)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .allowsHitTesting(false)
                        }
                        .overlay(alignment: .bottomLeading) {
                            if let v = card.views {
                                HStack(spacing: 3) {
                                    Image(systemName: "play.rectangle")
                                        .font(.system(size: 9.5, weight: .semibold))
                                    Text(formatCount(v))
                                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                }
                                .foregroundStyle(.white.opacity(0.95))
                                .padding(.leading, 6).padding(.bottom, 5)
                            }
                        }
                        .overlay(alignment: .bottomTrailing) {
                            if let d = card.duration, d > 0 {
                                Text(formatTime(Double(d)))
                                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(.white.opacity(0.95))
                                    .padding(.trailing, 6).padding(.bottom, 5)
                            }
                        }
                        .overlay(alignment: .bottom) { ProgressLine(card: card) }
                        .background(HeroAnchorView(ref: heroAnchor))
                        .modifier(HeroSourceMaskModifier(bvid: card.bvid))
                    Group {
                        if card.highlights.isEmpty {
                            Text(card.title)
                        } else {
                            Text(highlightedTitle)
                        }
                    }
                    .font(.system(size: 13.5, weight: .semibold))
                    .lineLimit(2, reservesSpace: true)
                    .lineSpacing(1.5)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .foregroundStyle(Theme.text)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.pressableCard)

            HStack(spacing: 2) {
                Button {
                    performOpen()
                } label: {
                    HStack(spacing: 4) {
                        if !card.owner.isEmpty {
                            Text(card.owner)
                                .lineLimit(1)
                        } else if let r = card.reason, !r.isEmpty {
                            Text(r)
                                .foregroundStyle(Theme.pink)
                                .lineLimit(1)
                        }
                    }
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.meta)
                    .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Menu {
                    CardMenu(card: card, removeAction: removeAction, showDislike: showDislike)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.text3)
                        .frame(width: 32, height: 28)
                        .contentShape(Rectangle())
                }
            }
        }
        .contentShape(Rectangle())
    }

    private var standardIOSBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                performOpen()
            } label: {
                VStack(alignment: .leading, spacing: 9) {
                    Cover(url: card.cover, width: 640, radius: 14)
                        .overlay(alignment: .topTrailing) {
                            if let badge = card.badge, !badge.isEmpty {
                                Text(badge)
                                    .font(.system(size: 10.5, weight: .bold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(Theme.pink, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                    .padding(8)
                            }
                        }
                        .overlay(alignment: .bottomTrailing) { DurationBadge(seconds: card.duration, radius: 6) }
                        .overlay(alignment: .bottom) { ProgressLine(card: card) }
                        .background(HeroAnchorView(ref: heroAnchor))
                        .modifier(HeroSourceMaskModifier(bvid: card.bvid))
                    Group {
                        if card.highlights.isEmpty {
                            Text(card.title)
                        } else {
                            Text(highlightedTitle)
                        }
                    }
                        .font(.system(size: 15, weight: .bold))
                        .lineLimit(2)
                        .lineSpacing(2)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, minHeight: 40, alignment: .topLeading)
                        .foregroundStyle(Theme.text)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.pressableCard)

            HStack(spacing: 4) {
                Button {
                    performOpen()
                } label: {
                    HStack(spacing: 0) {
                        if let rank { Text("No.\(rank) · ").fixedSize() }
                        if !card.owner.isEmpty {
                            CardOwnerAvatar(url: card.ownerFace, name: card.owner, size: 20)
                                .padding(.trailing, 6)
                            Text(card.owner).layoutPriority(1)
                        }
                        if let tail = styleOneTail { Text((card.owner.isEmpty ? "" : " · ") + tail).lineLimit(1) }
                    }
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.meta)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Menu {
                    CardMenu(card: card, removeAction: removeAction, showDislike: showDislike)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.text3)
                        .frame(width: 44, height: 34)
                        .contentShape(Rectangle())
                }
            }
        }
        .contentShape(Rectangle())
    }
    #endif

    /// Search matches in pink, like the website.
    private var highlightedTitle: AttributedString {
        var a = AttributedString(card.title)
        for w in Set(card.highlights) {
            var from = a.startIndex
            while from < a.endIndex, let r = a[from...].range(of: w, options: .caseInsensitive) {
                a[r].foregroundColor = Theme.pink
                from = r.upperBound
            }
        }
        return a
    }

    private var styleOneTail: String? {
        var parts: [String] = []
        if rank == nil, let r = card.reason, !r.isEmpty { parts.append(r) }
        if let v = card.views { parts.append(Lf("%@ 播放", "\(formatCount(v))")) }
        if rank == nil {
            if let d = card.viewedAt { parts.append(formatRelativeDate(d)) } else if let d = card.pubdate { parts.append(formatRelativeDate(d)) }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// 2×3 "继续观看" tile.
struct QuickTile: View {
    let card: VideoCard
    #if os(iOS)
    var heroAnchor: HeroAnchorRef? = nil
    #endif
    @State private var hover = false
    var body: some View {
        HStack(spacing: 12) {
            Color.clear.frame(width: 112, height: 64)
                .overlay(RemoteImage(url: thumbnail(card.cover, width: 240)))
                .overlay(alignment: .bottom) { ProgressLine(card: card) }
                .clipped()
                #if os(iOS)
                .background { if let heroAnchor { HeroAnchorView(ref: heroAnchor) } }
                .modifier(HeroSourceMaskModifier(bvid: card.bvid))
                #endif
            VStack(alignment: .leading, spacing: 2) {
                Text(card.title).font(.system(size: 13.5, weight: .bold)).lineLimit(1)
                Text(remaining).font(.system(size: 12)).foregroundStyle(Theme.text2)
            }
            .padding(.trailing, Platform.isIOS ? 10 : 0)
            Spacer(minLength: 0)
            #if os(macOS)
            Image(systemName: "play.fill").font(.system(size: 13)).foregroundStyle(Theme.onPrimary)
                .frame(width: 32, height: 32).background(Theme.pink, in: Circle()).padding(.trailing, 10)
                .scaleEffect(hover ? 1 : 0.5).opacity(hover ? 1 : 0)
            #endif
        }
        .frame(height: 64)
        .background(Theme.text.opacity(hover ? 0.12 : 0.06))
        .clipShape(RoundedRectangle(cornerRadius: Platform.isIOS ? 10 : 6, style: .continuous))
        .contentShape(Rectangle())
        .cardHover($hover)
    }

    private var remaining: String {
        guard let p = card.progress, let d = card.duration, d > 0 else { return card.owner }
        if p < 0 { return L("已看完") }
        let left = max(0, d - p)
        return left >= 3600 ? Lf("剩余 %@ 小时 %@ 分", "\(left / 3600)", "\(left / 60 % 60)") : Lf("剩余 %@ 分钟", "\(max(1, left / 60))")
    }
}

#if os(iOS)
/// Compact horizontal continue-watching card for iPhone HomePage (keeps above-the-fold tight).
struct PhoneContinueTile: View {
    let card: VideoCard
    @State private var heroAnchor = HeroAnchorRef()

    var body: some View {
        Button {
            HeroTransitionCoordinator.shared.openWithHero(card: card, sourceAnchor: heroAnchor, sourceRadius: 8, app: AppModel.shared)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                ZStack(alignment: .bottom) {
                    Color.clear
                        .frame(width: 152, height: 86)
                        .overlay(RemoteImage(url: thumbnail(card.cover, width: 320)))
                        .clipped()
                    LinearGradient(colors: [.clear, .black.opacity(0.72)], startPoint: .top, endPoint: .bottom)
                        .frame(height: 26)
                    HStack {
                        Text(remaining)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.95))
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 6).padding(.bottom, 5)
                    ProgressLine(card: card)
                }
                .frame(width: 152, height: 86)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .background(HeroAnchorView(ref: heroAnchor))
                .modifier(HeroSourceMaskModifier(bvid: card.bvid))
                Text(card.title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                    .frame(width: 152, alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressableCard)
    }

    private var remaining: String {
        guard let p = card.progress, let d = card.duration, d > 0 else { return card.owner }
        if p < 0 { return L("已看完") }
        let left = max(0, d - p)
        return left >= 3600 ? Lf("剩余 %@ 小时 %@ 分", "\(left / 3600)", "\(left / 60 % 60)") : Lf("剩余 %@ 分钟", "\(max(1, left / 60))")
    }
}

/// High-density left-thumbnail, right-text video list row for iPhone History, Watch Later & Favorites.
struct VideoListRow: View {
    let card: VideoCard
    var removeAction: ((VideoCard) -> Void)? = nil
    var showDislike = false
    @State private var heroAnchor = HeroAnchorRef()

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Button {
                HeroTransitionCoordinator.shared.openWithHero(card: card, sourceAnchor: heroAnchor, sourceRadius: 8, app: AppModel.shared)
            } label: {
                HStack(alignment: .top, spacing: 10) {
                    Color.clear
                        .frame(width: 132, height: 74)
                        .overlay(RemoteImage(url: thumbnail(card.cover, width: 320)))
                        .overlay(alignment: .bottomTrailing) { DurationBadge(seconds: card.duration, radius: 4) }
                        .overlay(alignment: .bottom) { ProgressLine(card: card) }
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .background(HeroAnchorView(ref: heroAnchor))
                        .modifier(HeroSourceMaskModifier(bvid: card.bvid))

                    VStack(alignment: .leading, spacing: 4) {
                        Text(card.title)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Theme.text)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 2)
                        if !card.owner.isEmpty {
                            Text(card.owner)
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.text2)
                                .lineLimit(1)
                        }
                        if let meta = metaLine {
                            Text(meta)
                                .font(.system(size: 11.5))
                                .foregroundStyle(Theme.text3)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 74, alignment: .topLeading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.pressableCard)

            Menu {
                CardMenu(card: card, removeAction: removeAction, showDislike: showDislike)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.text3)
                    .frame(width: 34, height: 44)
                    .contentShape(Rectangle())
            }
        }
        .padding(.vertical, 2)
    }

    private var metaLine: String? {
        var parts: [String] = []
        if let v = card.views { parts.append(Lf("%@ 播放", formatCount(v))) }
        if let d = card.viewedAt { parts.append(formatRelativeDate(d)) }
        else if let d = card.pubdate { parts.append(formatRelativeDate(d)) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
#endif

struct LibraryRow: View {
    let cover: URL?
    let title: String
    let meta: String
    var progress: VideoCard? = nil
    var selected = false
    var placeholderIcon: String? = nil
    @State private var hover = false

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let placeholderIcon {
                    Image(systemName: placeholderIcon).font(.system(size: 16)).foregroundStyle(Theme.text2)
                        .frame(width: 76, height: 43).background(Theme.raised)
                } else {
                    Color.clear.frame(width: 76, height: 43)
                        .overlay(RemoteImage(url: thumbnail(cover, width: 160)))
                        .overlay(alignment: .bottom) { if let progress { ProgressLine(card: progress) } }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 5))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13.5)).lineLimit(1).foregroundStyle(selected ? Theme.pink : Theme.text)
                Text(meta).font(.system(size: 12)).lineLimit(1).foregroundStyle(Theme.meta)
            }
            Spacer(minLength: 0)
        }
        .padding(6)
        // The sidebar panel is r10 and the rows sit 6pt inside it: 10 − 6.
        .background(selected ? Theme.raised : (hover ? Theme.rowHover : .clear), in: RoundedRectangle(cornerRadius: 4))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
    }
}

struct CardMenu: View {
    let card: VideoCard
    var removeAction: ((VideoCard) -> Void)?
    var showDislike: Bool = false
    var body: some View {
        Button(L("打开")) { AppModel.shared.open(card) }
        Button(L("在底部播放")) { AppModel.shared.playInBackground(card, userInitiated: true) }
        if AppModel.shared.account.loggedIn {
            Button(L("添加到稍后再看")) { AppModel.shared.addToWatchLater(card) }
        }
        if let mid = card.ownerMid, mid > 0 {
            Button(L("查看 UP 主主页")) { AppModel.shared.go(.space(mid)) }
        }
        if showDislike {
            Menu {
                if let meta = card.feedMeta, !meta.dislikeOptions.isEmpty {
                    ForEach(meta.dislikeOptions) { option in
                        Button(option.name) { AppModel.shared.dislike(card, option: option) }
                    }
                    if !meta.feedbackOptions.isEmpty {
                        Divider()
                        ForEach(meta.feedbackOptions) { option in
                            Button(option.name) { AppModel.shared.dislike(card, option: option) }
                        }
                    }
                } else {
                    Button(L("不再推荐此视频")) { AppModel.shared.dislike(card, option: nil, blockOwner: false) }
                    if let mid = card.ownerMid, mid > 0, !card.owner.isEmpty {
                        Button(Lf("不再推荐 UP 主：%@", card.owner)) { AppModel.shared.dislike(card, option: nil, blockOwner: true) }
                    }
                }
            } label: {
                Label(L("不感兴趣"), systemImage: "hand.thumbsdown")
            }
        }
        if let removeAction { Button(L("从列表中移除")) { removeAction(card) } }

        Divider()
        Button(L("复制链接")) { AppModel.shared.copyLink(card) }
        Button(L("在浏览器中打开")) { Platform.openURL(card.url) }
    }
}

/// Favourite-folder picker used by the video page and 精选.
struct FavPopover: View {
    @ObservedObject var actions: VideoActions
    let close: () -> Void
    @State private var original: [FavFolder] = []
    @State private var edited: [FavFolder] = []
    @State private var loading = true

    var body: some View {
        MenuSurface(width: Platform.isPhone ? nil : 280) {
            MenuHeader(text: L("添加到收藏夹"))
            if loading {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(12)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach($edited) { $f in
                            FolderRow(folder: $f)
                        }
                    }
                }
                .frame(maxHeight: Platform.isPhone ? 320 : 260)
                .fixedSize(horizontal: false, vertical: true)
            }
            MenuDivider()
            HStack(spacing: 8) {
                Spacer()
                PillButton(title: L("取消")) { close() }
                PillButton(title: L("完成"), filled: true) { actions.applyFavorites(original: original, edited: edited); close() }
                    .disabled(loading)
            }
            .padding(6)
        }
        .task {
            original = await actions.folders()
            edited = original
            loading = false
        }
    }
}

private struct FolderRow: View {
    @Binding var folder: FavFolder
    @State private var hover = false
    var body: some View {
        Button { withAnimation(Motion.press) { folder.contains.toggle() } } label: {
            HStack(spacing: 10) {
                Image(systemName: folder.contains ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 16))
                    .foregroundStyle(folder.contains ? Theme.pink : Theme.text3)
                    .contentTransition(.symbolEffect(.replace))
                Text(folder.title).font(.system(size: 13.5))
                Spacer()
                Text(verbatim: "\(folder.count)").font(.system(size: 12)).foregroundStyle(Theme.text3)
            }
            .padding(.horizontal, 10).frame(height: Platform.isIOS ? 42 : 36)
            .background(hover ? Theme.menuHover : .clear, in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .onHover { hover = $0 }
    }
}

/// Simple wrapping layout for tags.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, width: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > 0, x + sz.width > maxW { x = 0; y += rowH + spacing; rowH = 0 }
            x += sz.width + spacing
            rowH = max(rowH, sz.height)
            width = max(width, x)
        }
        return CGSize(width: min(width, maxW), height: y + rowH)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > bounds.minX, x + sz.width > bounds.maxX { x = bounds.minX; y += rowH + spacing; rowH = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: .unspecified)
            x += sz.width + spacing
            rowH = max(rowH, sz.height)
        }
    }
}

/// Thin white bar slider (volume).
struct ThinSlider: View {
    @Binding var value: Double
    @State private var hover = false
    @State private var dragging = false
    var body: some View {
        let active = hover || dragging || Platform.isIOS
        GeometryReader { g in
            let trackW = max(g.size.width, 1)
            let knob: CGFloat = Platform.isIOS ? 14 : 12
            let clamped = min(max(value, 0), 1)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Theme.line)
                    .frame(height: 4)
                Capsule()
                    .fill(hover || dragging ? Theme.pink : Theme.text)
                    .frame(width: min(max(trackW * clamped, 0), trackW), height: 4)
                Circle()
                    .fill(Theme.text)
                    .overlay(Circle().strokeBorder(Theme.line.opacity(0.35), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                    .frame(width: knob, height: knob)
                    .offset(x: min(max(trackW * clamped - knob / 2, 0), max(0, trackW - knob)))
                    .opacity(active ? 1 : 0)
            }
            .frame(height: knob)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in
                    dragging = true
                    value = min(max(v.location.x / trackW, 0), 1)
                }
                .onEnded { _ in dragging = false })
            .onHover { hover = $0 }
        }
        .frame(height: Platform.isIOS ? 32 : 14)
    }
}

/// 投币 choice.
struct CoinPopover: View {
    @ObservedObject var actions: VideoActions
    let close: () -> Void
    var body: some View {
        MenuSurface(width: 220) {
            MenuHeader(text: actions.relation.coin > 0 ? Lf("投币 · 已投 %@ 枚", "\(actions.relation.coin)") : L("投币 · 同时点赞"))
            MenuRow(title: L("投 1 枚硬币"), icon: "bitcoinsign.circle", enabled: actions.relation.coin < 2) { actions.coin(1); close() }
            MenuRow(title: L("投 2 枚硬币"), icon: "bitcoinsign.circle.fill", enabled: actions.relation.coin < 1) { actions.coin(2); close() }
        }
    }
}

/// Grey dropdown from the settings design.
struct Dropdown<Value: Hashable>: View {
    let options: [(Value, String)]
    @Binding var selection: Value
    @State private var open = false
    @State private var id = UUID().uuidString
    var body: some View {
        Button { withAnimation(Motion.pop) { open.toggle() } } label: {
            DropdownLabel(text: options.first { $0.0 == selection }?.1 ?? "")
        }
        .buttonStyle(.pressable)
        .floatingPanel(id: "dropdown-\(id)", isPresented: $open, placement: .below(.trailing)) {
            MenuSurface {
                ForEach(options, id: \.0) { v, t in
                    MenuRow(title: t, selected: v == selection) {
                        selection = v
                        open = false
                    }
                }
            }
            .frame(minWidth: 200)
        }
    }
}

/// The ".fill" variant of an SF Symbol when one exists (some, like dot.radiowaves, have none).
func filledSymbol(_ name: String) -> String {
    Platform.filledSymbol(name)
}
