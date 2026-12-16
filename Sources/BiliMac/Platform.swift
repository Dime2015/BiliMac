import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import SwiftUI

#if os(macOS)
import AppKit

typealias PlatformImage = NSImage
typealias PlatformColor = NSColor
typealias PlatformFont = NSFont
#elseif os(iOS)
import AVFoundation
import MediaPlayer
import UIKit

typealias PlatformImage = UIImage
typealias PlatformColor = UIColor
typealias PlatformFont = UIFont
#endif

extension PlatformColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        let r = CGFloat((hex >> 16) & 0xFF) / 255
        let g = CGFloat((hex >> 8) & 0xFF) / 255
        let b = CGFloat(hex & 0xFF) / 255
        #if os(macOS)
        self.init(srgbRed: r, green: g, blue: b, alpha: alpha)
        #else
        self.init(red: r, green: g, blue: b, alpha: alpha)
        #endif
    }

    /// Primary text for native text views, following the active appearance.
    static var themeText: PlatformColor {
        #if os(macOS)
        return NSColor(name: nil) { a in
            a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .white : NSColor(hex: 0x18191C)
        }
        #else
        return UIColor { t in
            t.userInterfaceStyle == .dark ? .white : UIColor(hex: 0x18191C)
        }
        #endif
    }

    /// Placeholder text colour for search/chat fields.
    static var themePlaceholder: PlatformColor {
        #if os(macOS)
        return NSColor(name: nil) { a in
            a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(white: 1, alpha: 0.42) : NSColor(hex: 0x9499A0)
        }
        #else
        return UIColor { t in
            t.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.42) : UIColor(hex: 0x9499A0)
        }
        #endif
    }

    /// Extracts hue and saturation in sRGB space for cover-art tinting.
    var srgbHueSaturation: (h: CGFloat, s: CGFloat)? {
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        #if os(macOS)
        guard let c = usingColorSpace(.sRGB) else { return nil }
        c.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return (h, s)
        #else
        if getHue(&h, saturation: &s, brightness: &b, alpha: &a) { return (h, s) }
        return nil
        #endif
    }
}

extension Color {
    /// A colour that follows the appearance it is drawn in (the app setting, or the forced-dark player).
    static func dyn(_ dark: PlatformColor, _ light: PlatformColor) -> Color {
        #if os(macOS)
        return Color(nsColor: NSColor(name: nil) { a in a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light })
        #else
        return Color(uiColor: UIColor { t in t.userInterfaceStyle == .dark ? dark : light })
        #endif
    }

    static func dyn(_ dark: UInt32, _ light: UInt32, darkAlpha: CGFloat = 1, lightAlpha: CGFloat = 1) -> Color {
        dyn(PlatformColor(hex: dark, alpha: darkAlpha), PlatformColor(hex: light, alpha: lightAlpha))
    }
}

extension PlatformImage {
    var platformCGImage: CGImage? {
        #if os(macOS)
        return cgImage(forProposedRect: nil, context: nil, hints: nil)
        #else
        return cgImage
        #endif
    }

    static func fromCGImage(_ cg: CGImage) -> PlatformImage {
        #if os(macOS)
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        #else
        return UIImage(cgImage: cg)
        #endif
    }

    static func fromURL(_ url: URL) -> PlatformImage? {
        #if os(macOS)
        return NSImage(contentsOf: url)
        #else
        return UIImage(contentsOfFile: url.path)
        #endif
    }

    private static let colorSpaceLock = NSLock()
    private static var _displayColorSpace: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    static var displayColorSpace: CGColorSpace {
        colorSpaceLock.withLock { _displayColorSpace }
    }

    #if os(macOS)
    @MainActor static func refreshDisplayColorSpace() {
        let cs = NSScreen.main?.colorSpace?.cgColorSpace
            ?? NSScreen.screens.first?.colorSpace?.cgColorSpace
            ?? CGColorSpace(name: CGColorSpace.displayP3)
            ?? CGColorSpace(name: CGColorSpace.sRGB)!
        colorSpaceLock.withLock { _displayColorSpace = cs }
    }
    #elseif os(iOS)
    @MainActor static func refreshDisplayColorSpace() {
        let gamut = (Platform.mainWindowScene?.screen ?? UIScreen.main).traitCollection.displayGamut
        let cs: CGColorSpace
        if gamut == .P3, let p3 = CGColorSpace(name: CGColorSpace.displayP3) {
            cs = p3
        } else {
            cs = CGColorSpace(name: CGColorSpace.sRGB)!
        }
        colorSpaceLock.withLock { _displayColorSpace = cs }
    }
    #endif

    /// Decodes compressed image data (WebP/JPEG/PNG) off the main thread and blits into display-matched
    /// BGRA8888 (opaque when alpha is absent) so CoreAnimation / ColorSync perform zero runtime conversions.
    static func decodedCGImage(from data: Data, maxPixelSize: Int = 1600) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let decoded: CGImage?
        if let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
           let pw = props[kCGImagePropertyPixelWidth] as? Int,
           let ph = props[kCGImagePropertyPixelHeight] as? Int,
           max(pw, ph) > maxPixelSize {
            let opts: [CFString: Any] = [
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            decoded = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
        } else {
            decoded = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        }
        guard let raw = decoded else { return nil }
        let w = raw.width, h = raw.height
        guard w > 0, h > 0 else { return raw }
        let aInfo = raw.alphaInfo
        let isOpaque = (aInfo == .none || aInfo == .noneSkipFirst || aInfo == .noneSkipLast)
        let alphaFlag = isOpaque ? CGImageAlphaInfo.noneSkipFirst.rawValue : CGImageAlphaInfo.premultipliedFirst.rawValue
        let bitmapInfo = alphaFlag | CGBitmapInfo.byteOrder32Little.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: displayColorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return raw
        }
        ctx.interpolationQuality = .high
        ctx.draw(raw, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage() ?? raw
    }

    static func decodedFromData(_ data: Data) -> PlatformImage? {
        if let cg = decodedCGImage(from: data, maxPixelSize: 1600) {
            return fromCGImage(cg)
        }
        return PlatformImage(data: data)
    }
}

extension Image {
    init(platformImage: PlatformImage) {
        #if os(macOS)
        self.init(nsImage: platformImage)
        #else
        self.init(uiImage: platformImage)
        #endif
    }
}

enum AppFormFactor: Equatable {
    case mac
    case pad
    case phonePortrait
    case phoneLandscape

    var isPhone: Bool { self == .phonePortrait || self == .phoneLandscape }
    var isPhonePortrait: Bool { self == .phonePortrait }
    var isPhoneLandscape: Bool { self == .phoneLandscape }
    var isPad: Bool { self == .pad }
}

private struct AppFormFactorKey: EnvironmentKey {
    static let defaultValue: AppFormFactor = {
        #if os(macOS)
        return .mac
        #else
        return UIDevice.current.userInterfaceIdiom == .phone ? .phonePortrait : .pad
        #endif
    }()
}

extension EnvironmentValues {
    var appFormFactor: AppFormFactor {
        get { self[AppFormFactorKey.self] }
        set { self[AppFormFactorKey.self] = newValue }
    }
}

#if os(iOS)
/// Locks iPhone browsing views to portrait and switches cleanly to landscape for fullscreen playback.
/// iPad keeps full multi-orientation freedom untouched.
@MainActor final class PhoneOrientationManager {
    static let shared = PhoneOrientationManager()
    private(set) var isLandscapeFullscreen = false

    var supportedMask: UIInterfaceOrientationMask {
        guard Platform.isPhone else { return .all }
        return isLandscapeFullscreen ? .landscape : .portrait
    }

    func setLandscapeFullscreen(_ enabled: Bool) {
        guard Platform.isPhone else { return }
        guard isLandscapeFullscreen != enabled else { return }
        isLandscapeFullscreen = enabled
        updateOrientation(to: enabled ? .landscapeRight : .portrait)
    }

    func enforceCurrentOrientation() {
        guard Platform.isPhone else { return }
        updateOrientation(to: isLandscapeFullscreen ? .landscapeRight : .portrait)
    }

    private func updateOrientation(to mask: UIInterfaceOrientationMask) {
        if let root = Platform.mainWindow?.rootViewController {
            var vc: UIViewController? = root
            while let current = vc {
                current.setNeedsUpdateOfSupportedInterfaceOrientations()
                vc = current.presentedViewController
            }
        }
        Platform.mainWindowScene?.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
    }
}
#endif

enum Platform {
    static var isIOS: Bool {
        #if os(iOS)
        return true
        #else
        return false
        #endif
    }

    static var isMacOS: Bool { !isIOS }

    static var isPhone: Bool {
        #if os(iOS)
        return UIDevice.current.userInterfaceIdiom == .phone
        #else
        return false
        #endif
    }

    static var isPad: Bool {
        #if os(iOS)
        return UIDevice.current.userInterfaceIdiom == .pad
        #else
        return false
        #endif
    }

    static var deviceDisplayName: String {
        #if os(iOS)
        return isPhone ? "iPhone" : "iPad"
        #else
        return "Mac"
        #endif
    }

    #if os(iOS)
    @MainActor static var screenScale: CGFloat {
        (mainWindowScene?.screen ?? UIScreen.main).scale
    }
    #endif

    @MainActor static func openURL(_ url: URL) {
        #if os(macOS)
        NSWorkspace.shared.open(url)
        #else
        UIApplication.shared.open(url)
        #endif
    }

    @MainActor static func revealFile(_ url: URL) {
        #if os(macOS)
        NSWorkspace.shared.activateFileViewerSelecting([url])
        #else
        shareFile(url)
        #endif
    }

    @MainActor static func shareFile(_ url: URL) {
        #if os(iOS)
        guard let root = activeWindow?.rootViewController else { return }
        var presenter = root
        while let next = presenter.presentedViewController { presenter = next }
        let av = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        if let pop = av.popoverPresentationController {
            pop.sourceView = presenter.view
            pop.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 1, height: 1)
            pop.permittedArrowDirections = []
        }
        presenter.present(av, animated: true)
        #endif
    }

    static func copyString(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }

    @MainActor static func endEditing() {
        #if os(macOS)
        if let w = NSApp.keyWindow, let t = w.firstResponder as? NSText, t.isEditable {
            w.makeFirstResponder(nil)
        }
        #else
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        #endif
    }

    private static let symbolLock = NSLock()
    private static var filledSymbolCache: [String: String] = [:]

    static func filledSymbol(_ name: String) -> String {
        symbolLock.lock()
        if let cached = filledSymbolCache[name] {
            symbolLock.unlock()
            return cached
        }
        symbolLock.unlock()
        #if os(macOS)
        let resolved = NSImage(systemSymbolName: name + ".fill", accessibilityDescription: nil) != nil ? name + ".fill" : name
        #else
        let resolved = UIImage(systemName: name + ".fill") != nil ? name + ".fill" : name
        #endif
        symbolLock.lock()
        filledSymbolCache[name] = resolved
        symbolLock.unlock()
        return resolved
    }

    private static let qrContext = CIContext()

    static func qrImage(_ text: String) -> PlatformImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        f.correctionLevel = "M"
        guard let out = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)) else { return nil }
        #if os(macOS)
        let rep = NSCIImageRep(ciImage: out)
        let img = NSImage(size: rep.size)
        img.addRepresentation(rep)
        return img
        #else
        guard let cg = qrContext.createCGImage(out, from: out.extent) else { return nil }
        return UIImage(cgImage: cg)
        #endif
    }

    #if os(iOS)
    @MainActor static var mainWindowScene: UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.session.role == .windowApplication }
        return scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
    }

    @MainActor static var mainWindow: UIWindow? {
        mainWindowScene?.windows.first(where: \.isKeyWindow) ?? mainWindowScene?.windows.first
    }

    @MainActor static var activeWindowScene: UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
    }

    @MainActor static var activeWindow: UIWindow? {
        activeWindowScene?.windows.first(where: \.isKeyWindow) ?? activeWindowScene?.windows.first
    }

    @MainActor private static var savedDimBrightness: CGFloat?

    @MainActor static func enterZeroBrightnessDim() {
        guard let screen = mainWindowScene?.screen else { return }
        if savedDimBrightness == nil {
            savedDimBrightness = max(screen.brightness, 0.15)
        }
        screen.brightness = 0.0
    }

    @MainActor static func exitZeroBrightnessDim() {
        guard let saved = savedDimBrightness else { return }
        savedDimBrightness = nil
        mainWindowScene?.screen.brightness = min(max(saved, 0.1), 1.0)
    }

    @MainActor static func screenBrightness() -> CGFloat {
        (mainWindowScene ?? activeWindowScene)?.screen.brightness ?? 0.5
    }

    @MainActor static func setScreenBrightness(_ value: CGFloat) {
        (mainWindowScene ?? activeWindowScene)?.screen.brightness = min(max(value, 0.05), 1.0)
    }

    @MainActor static var isSystemVolumeAvailable: Bool {
        VolumeRouteCoordinator.shared.isSystemVolumeAvailable
    }

    @MainActor static func systemVolume() -> Float {
        VolumeRouteCoordinator.shared.currentSystemVolume()
    }

    @MainActor static func beginSystemVolumeGesture() {
        VolumeRouteCoordinator.shared.beginSystemVolumeGesture()
    }

    @MainActor static func setSystemVolume(_ value: Float) -> Bool {
        VolumeRouteCoordinator.shared.setSystemVolume(value)
    }

    @MainActor static func endSystemVolumeGesture() {
        VolumeRouteCoordinator.shared.endSystemVolumeGesture()
    }
    #endif
}

extension View {
    @ViewBuilder func hoverCursor() -> some View {
        #if os(macOS)
        onHover { inside in inside ? NSCursor.pointingHand.push() : NSCursor.pop() }
        #else
        self
        #endif
    }

    /// Ensures touch targets are at least 44×44 pt on iPadOS while remaining untouched on macOS.
    @ViewBuilder func touchHitTarget(_ minSize: CGFloat = 44) -> some View {
        #if os(iOS)
        frame(minWidth: minSize, minHeight: minSize)
            .contentShape(Rectangle())
        #else
        self
        #endif
    }
}
