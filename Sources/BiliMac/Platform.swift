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

    static func decodedFromData(_ data: Data) -> PlatformImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return PlatformImage(data: data) }
        if let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
           let pw = props[kCGImagePropertyPixelWidth] as? Int,
           let ph = props[kCGImagePropertyPixelHeight] as? Int,
           max(pw, ph) > 1600 {
            let opts: [CFString: Any] = [
                kCGImageSourceThumbnailMaxPixelSize: 1600,
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            if let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) {
                return fromCGImage(cg)
            }
        }
        guard let cg = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else {
            return PlatformImage(data: data)
        }
        return fromCGImage(cg)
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

enum Platform {
    static var isIOS: Bool {
        #if os(iOS)
        return true
        #else
        return false
        #endif
    }

    static var isMacOS: Bool { !isIOS }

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
        SystemVolumeController.shared.isAvailable
    }

    @MainActor static func systemVolume() -> Float {
        SystemVolumeController.shared.currentVolume()
    }

    @MainActor static func beginSystemVolumeGesture() {
        SystemVolumeController.shared.beginGesture()
    }

    @MainActor static func setSystemVolume(_ value: Float) -> Bool {
        SystemVolumeController.shared.setVolume(value)
    }

    @MainActor static func endSystemVolumeGesture() {
        SystemVolumeController.shared.endGesture()
    }
    #endif
}

#if os(iOS)
/// Drives iPadOS hardware / AirPlay output volume during vertical touch swipes via an offscreen MPVolumeView.
@MainActor
private final class SystemVolumeController {
    static let shared = SystemVolumeController()

    private lazy var volumeView: MPVolumeView = {
        let v = MPVolumeView(frame: CGRect(x: -1000, y: -1000, width: 100, height: 40))
        v.alpha = 0.01
        v.isUserInteractionEnabled = false
        return v
    }()
    private var detachWorkItem: DispatchWorkItem?
    private var lastTargetVolume: Float?

    private init() {}

    var isAvailable: Bool {
        findSlider(in: volumeView) != nil
    }

    func currentVolume() -> Float {
        AVAudioSession.sharedInstance().outputVolume
    }

    func beginGesture() {
        detachWorkItem?.cancel()
        detachWorkItem = nil
        if volumeView.superview == nil, let window = Platform.mainWindow ?? Platform.activeWindow {
            window.addSubview(volumeView)
            volumeView.layoutIfNeeded()
        }
    }

    func setVolume(_ value: Float) -> Bool {
        let clamped = min(max(value, 0), 1)
        let justAttached = (volumeView.superview == nil)
        beginGesture()
        guard let slider = findSlider(in: volumeView) else { return false }
        lastTargetVolume = clamped
        slider.setValue(clamped, animated: false)
        slider.sendActions(for: .valueChanged)
        if justAttached {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
                guard let self,
                      self.volumeView.superview != nil,
                      let target = self.lastTargetVolume,
                      let s = self.findSlider(in: self.volumeView) else { return }
                s.setValue(target, animated: false)
                s.sendActions(for: .valueChanged)
            }
        }
        return true
    }

    func endGesture() {
        findSlider(in: volumeView)?.sendActions(for: .touchUpInside)
        detachWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.volumeView.removeFromSuperview()
            self?.lastTargetVolume = nil
        }
        detachWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: item)
    }

    private func findSlider(in view: UIView) -> UISlider? {
        if let slider = view as? UISlider { return slider }
        for subview in view.subviews {
            if let slider = findSlider(in: subview) { return slider }
        }
        return nil
    }
}
#endif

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
