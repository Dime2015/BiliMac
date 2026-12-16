import SwiftUI
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

@main
struct BiliMacApp: App {
    #if os(macOS)
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    #elseif os(iOS)
    @UIApplicationDelegateAdaptor(IOSAppDelegate.self) var delegate
    @ObservedObject private var settings = AppSettings.shared
    #endif
    @StateObject private var app = AppModel.shared

    var body: some Scene {
        WindowGroup("BiliMac", id: "main") {
            #if os(iOS)
            IOSRootSceneHost()
                .environmentObject(app)
                .tint(Theme.pink)
                .task { await app.start() }
                .statusBarHidden(app.immersive)
                .persistentSystemOverlays(app.immersive ? .hidden : .automatic)
                .onOpenURL { url in
                    ExternalDisplayManager.shared.handleIncomingURL(url)
                }
            #else
            RootView()
                .environmentObject(app)
                .tint(Theme.pink)
                .task { await app.start() }
            #endif
        }
        #if os(macOS)
        .defaultSize(width: 1440, height: 900)
        .windowResizability(.contentMinSize)
        .windowStyle(.hiddenTitleBar)
        #endif
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(replacing: .appSettings) {
                Button(L("设置…")) { app.go(.settings) }.keyboardShortcut(",", modifiers: .command)
            }
            CommandGroup(after: .textEditing) {
                Button(L("搜索")) {
                    #if os(macOS)
                    SearchNSTextField.focusRequested = true
                    let w = NSApp.keyWindow ?? NSApp.windows.first { $0.isVisible && $0.canBecomeMain }
                    if let w, let f = w.contentView?.firstDescendant(of: SearchNSTextField.self) {
                        NSApp.activate(ignoringOtherApps: true)
                        w.makeKeyAndOrderFront(nil)
                        w.makeFirstResponder(f)
                    }
                    #else
                    NotificationCenter.default.post(name: .init("BiliMacFocusSearch"), object: nil)
                    #endif
                }
                .keyboardShortcut("f", modifiers: .command)
            }
            CommandGroup(after: .sidebar) {
                Button(L("后退")) { app.goBack() }.keyboardShortcut("[", modifiers: .command)
                Button(L("前进")) { app.goForward() }.keyboardShortcut("]", modifiers: .command)
            }
            CommandMenu(L("播放")) {
                Button(L("播放 / 暂停")) { app.nowPlaying?.togglePlay() }
                #if os(iOS)
                    .keyboardShortcut(.space, modifiers: [])
                #endif
                Button(L("下一个")) { app.playNext() }
                Button(L("上一个")) { app.playPrevious() }
                Divider()
                Button(L("切换弹幕")) { AppSettings.shared.danmakuOn.toggle() }
                #if os(iOS)
                    .keyboardShortcut("d", modifiers: [])
                #endif
                Button(L("切换统计信息")) { AppSettings.shared.showStats.toggle() }
                Button(L("应用内全屏")) { app.toggleAppFull() }
                #if os(iOS)
                    .keyboardShortcut("f", modifiers: [])
                #endif
                #if os(macOS)
                Button(L("屏幕全屏")) { app.toggleScreenFull() }
                #endif
            }
        }
    }
}

#if os(macOS)
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ n: Notification) {
        do { try HLSProxy.shared.start() } catch { log("proxy start failed: \(error)") }
        cleanStaleTempMediaFiles()
        NSApp.setActivationPolicy(.regular)
        onMainThread { PlatformImage.refreshDisplayColorSpace() }
        onMainThread { AppSettings.shared.appearance.apply() }
        if !Env.benchQuiet { NSApp.activate(ignoringOtherApps: true) }
        onMainThread { InputRouter.shared.install() }
        onMainThread { HangRecorder.start() }
        if let size = Env.windowSize {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                if let w = NSApp.windows.first(where: { $0.canBecomeMain }) {
                    w.setContentSize(size)
                    // Quiet benchmarks sit in the bottom-right corner instead of the middle of the screen.
                    if Env.benchQuiet, let v = w.screen?.visibleFrame { w.setFrameOrigin(NSPoint(x: v.maxX - w.frame.width, y: v.minY)) } else { w.center() }
                }
            }
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }
}

extension NSView {
    func firstDescendant<T: NSView>(of type: T.Type) -> T? {
        for v in subviews {
            if let t = v as? T { return t }
            if let t = v.firstDescendant(of: type) { return t }
        }
        return nil
    }
}
#elseif os(iOS)
private struct IOSRootSceneHost: View {
    @Environment(\.colorScheme) private var systemScheme
    @EnvironmentObject var app: AppModel
    @ObservedObject private var settings = AppSettings.shared

    private var resolvedScheme: ColorScheme {
        settings.appearance.colorScheme ?? systemScheme
    }

    private var wantsDarkStatusBar: Bool {
        guard Platform.isPhone else { return false }
        if app.immersive { return true }
        switch app.layoutRoute {
        case .video, .live, .featured: return true
        default: return false
        }
    }

    var body: some View {
        Group {
            if Platform.isPhone {
                PhoneRootView()
            } else {
                RootView()
            }
        }
        .environment(\.colorScheme, resolvedScheme)
        .preferredColorScheme(wantsDarkStatusBar ? .dark : settings.appearance.colorScheme)
        .onAppear { syncWindowStyle() }
        .onChange(of: settings.appearance) { _, _ in syncWindowStyle() }
        .onChange(of: wantsDarkStatusBar) { _, _ in syncWindowStyle() }
    }

    private func syncWindowStyle() {
        if Platform.isPhone && wantsDarkStatusBar {
            for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
                for window in scene.windows {
                    window.overrideUserInterfaceStyle = .unspecified
                }
            }
        } else {
            settings.appearance.apply()
        }
    }
}

final class IOSAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        do { try HLSProxy.shared.start() } catch { log("proxy start failed: \(error)") }
        cleanStaleTempMediaFiles()
        Task { @MainActor in
            PlatformImage.refreshDisplayColorSpace()
            AppSettings.shared.appearance.apply()
            AudioSessionManager.shared.configureAndActivate()
            ExternalDisplayManager.shared.installLifecycleObservers()
            NowPlayingManager.shared.ensureCommandsInstalled()
        }
        return true
    }

    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        MainActor.assumeIsolated {
            PhoneOrientationManager.shared.supportedMask
        }
    }
}
#endif

private func cleanStaleTempMediaFiles() {
    Task.detached(priority: .background) {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory
        guard let urls = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles) else { return }
        let cutoff = Date().addingTimeInterval(-30)
        for u in urls {
            let name = u.lastPathComponent
            guard name.hasPrefix("bilimac-audio-") || name.hasPrefix("bilimac-fx-") || name.hasPrefix("bilimac-init-") else { continue }
            if let vals = try? u.resourceValues(forKeys: [.contentModificationDateKey]),
               let mod = vals.contentModificationDate, mod > cutoff { continue }
            try? fm.removeItem(at: u)
        }
    }
}
