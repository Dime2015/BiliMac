#if os(iOS)
import AVKit
import SwiftUI
import UIKit
#if canImport(BiliMacState)
import BiliMacState
#endif

// MARK: - Top Pull-Down Coordinator & Exclusion Registry

enum TopPullDismissContext: Equatable {
    case detailPage
    case fullscreenPlayer
    case cinemaRemote
}

/// Interactive pull-down drag state shared cleanly across container surfaces and root peek layers.
@MainActor
final class DetailDragCoordinator: ObservableObject {
    static let shared = DetailDragCoordinator()
    static let fullscreen = DetailDragCoordinator()
    static let cinemaRemote = DetailDragCoordinator()

    @Published var dragOffset: CGFloat = 0
    @Published var isDragging: Bool = false
    @Published var isDismissing: Bool = false
    @Published var crossedDetent: Bool = false

    func progress(for height: CGFloat) -> CGFloat {
        CGFloat(TopPullArbitration.dragProgress(dy: Double(dragOffset), containerHeight: Double(height)))
    }

    func updateDrag(_ dy: CGFloat) {
        guard !isDismissing else { return }
        let clamped = max(0, dy)
        isDragging = true
        dragOffset = clamped
        if clamped >= 88 && !crossedDetent {
            crossedDetent = true
            Haptics.impact(.light)
        } else if clamped < 74 && crossedDetent {
            crossedDetent = false
        }
    }

    func reset() {
        dragOffset = 0
        isDragging = false
        isDismissing = false
        crossedDetent = false
    }
}

/// Registers frames of interactive controls (e.g. SwiftUI custom Scrubbers) so top pull-down never steals slider drags.
@MainActor
private final class TopPullExclusionRegistry {
    static let shared = TopPullExclusionRegistry()
    private var views = NSHashTable<UIView>.weakObjects()

    func register(_ v: UIView) {
        if !views.contains(v) { views.add(v) }
    }

    func unregister(_ v: UIView) {
        views.remove(v)
    }

    func contains(windowPoint: CGPoint, in window: UIWindow) -> Bool {
        for v in views.allObjects {
            guard v.window === window, !v.isHidden, v.alpha >= 0.05 else { continue }
            let rectInWin = v.convert(v.bounds, to: window).insetBy(dx: -8, dy: -10)
            if rectInWin.contains(windowPoint) {
                return true
            }
        }
        return false
    }
}

private final class TopPullExcludeUIView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = false
    }
    required init?(coder: NSCoder) { fatalError() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            TopPullExclusionRegistry.shared.register(self)
        } else {
            TopPullExclusionRegistry.shared.unregister(self)
        }
    }
}

private struct TopPullExcludeBridge: UIViewRepresentable {
    func makeUIView(context: Context) -> TopPullExcludeUIView { TopPullExcludeUIView() }
    func updateUIView(_ uiView: TopPullExcludeUIView, context: Context) {}
}

extension View {
    /// Marks this region (e.g. scrubbers or custom horizontal sliders) as excluded from top pull-down dismissal.
    func topPullExcluded() -> some View {
        background(TopPullExcludeBridge())
    }
}

// MARK: - Unified Container-Level UIKit Pan Arbitrator

/// Attaches a container-level window-space downward `UIPanGestureRecognizer` across `VideoScreen`,
/// `RootView.fullPlayer`, and `ExternalCinemaRemoteView` with deterministic UIKit arbitration against
/// `UIScrollView`, `TouchPlayerGestureBridge`, `UISlider` / `MPVolumeView`, `AVRoutePickerView`,
/// `FloatingCenter` popovers, presented sheets/menus, and iPadOS system edges.
struct TopPullGestureInstaller: UIViewRepresentable {
    let contextKind: TopPullDismissContext
    let enabled: Bool
    var playerRectInAnchor: CGRect = .zero
    let onDrag: (CGFloat) -> Void
    let onEnd: (CGFloat, CGFloat) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> AnchorUIView {
        let v = AnchorUIView()
        v.backgroundColor = .clear
        v.isUserInteractionEnabled = false
        v.coordinator = context.coordinator
        context.coordinator.anchorView = v
        return v
    }

    func updateUIView(_ uiView: AnchorUIView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.syncRecognizerAttachment()
    }

    static func dismantleUIView(_ uiView: AnchorUIView, coordinator: Coordinator) {
        coordinator.detachRecognizer()
    }

    final class AnchorUIView: UIView {
        weak var coordinator: Coordinator?

        override func willMove(toWindow newWindow: UIWindow?) {
            super.willMove(toWindow: newWindow)
            if newWindow == nil {
                coordinator?.detachRecognizer()
            }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil {
                coordinator?.attachRecognizerIfNeeded(to: window)
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: TopPullGestureInstaller
        weak var anchorView: AnchorUIView?
        private weak var attachedWindow: UIWindow?
        private var panGR: UIPanGestureRecognizer?
        private weak var touchedScrollView: UIScrollView?

        init(parent: TopPullGestureInstaller) {
            self.parent = parent
        }

        func attachRecognizerIfNeeded(to window: UIWindow?) {
            guard let window else {
                detachRecognizer()
                return
            }
            if attachedWindow !== window {
                detachRecognizer()
                let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
                pan.maximumNumberOfTouches = 1
                pan.cancelsTouchesInView = true
                pan.name = "bilimac.topPull"
                pan.delegate = self
                pan.isEnabled = parent.enabled
                window.addGestureRecognizer(pan)
                panGR = pan
                attachedWindow = window
            } else {
                panGR?.isEnabled = parent.enabled
            }
        }

        func syncRecognizerAttachment() {
            if let win = anchorView?.window {
                attachRecognizerIfNeeded(to: win)
            } else {
                detachRecognizer()
            }
        }

        func detachRecognizer() {
            if let panGR, let win = attachedWindow {
                win.removeGestureRecognizer(panGR)
            }
            panGR = nil
            attachedWindow = nil
            touchedScrollView = nil
        }

        private func isExcludedTouchView(_ view: UIView?) -> Bool {
            var cur = view
            while let v = cur {
                if v is UISlider || v is AVRoutePickerView || v is FullAreaAirPlayContainer || v is UITextField || v is UITextView || v is UISwitch {
                    return true
                }
                let typeName = String(describing: type(of: v))
                if typeName.contains("MPVolume") || typeName.contains("VolumeSliderHostView") || typeName.contains("RoutePicker") {
                    return true
                }
                cur = v.superview
            }
            return false
        }

        private func enclosingVerticalScrollView(from view: UIView?, stoppingAt root: UIView) -> UIScrollView? {
            var cur = view
            while let v = cur, v !== root {
                if let sv = v as? UIScrollView, sv.isScrollEnabled {
                    let isVertical = sv.alwaysBounceVertical
                        || (sv.contentSize.height > sv.bounds.height + 2)
                        || !(sv.alwaysBounceHorizontal || sv.contentSize.width > sv.bounds.width + 2)
                    if isVertical {
                        return sv
                    }
                }
                cur = v.superview
            }
            return nil
        }

        private func acceptsStartPoint(localPt: CGPoint, bounds: CGRect, hasScrollView: Bool) -> Bool {
            let w = max(bounds.width, 1)
            let h = max(bounds.height, 1)
            if Platform.isPhone && parent.contextKind == .detailPage {
                // Allow touches starting slightly above local y=0 (top edge of grabber bar just below Dynamic Island).
                let expanded = CGRect(x: bounds.minX, y: bounds.minY - 28, width: bounds.width, height: bounds.height + 28)
                guard expanded.contains(localPt) else { return false }
            } else {
                guard bounds.contains(localPt) else { return false }
            }

            switch parent.contextKind {
            case .detailPage:
                if Platform.isPhone {
                    // 1. Grabber bar & upper margin (full width, including just below Dynamic Island)
                    if localPt.y <= 48 {
                        return true
                    }
                    // 2. Anywhere on the portrait inline player (full width) above the bottom scrubber strip,
                    //    plus the sticky tab bar right underneath the player.
                    if parent.playerRectInAnchor.width > 10 {
                        let playerPullZone = CGRect(
                            x: parent.playerRectInAnchor.minX,
                            y: parent.playerRectInAnchor.minY,
                            width: parent.playerRectInAnchor.width,
                            height: max(40, parent.playerRectInAnchor.height - 28)
                        )
                        if playerPullZone.contains(localPt) {
                            return true
                        }
                        if localPt.y >= parent.playerRectInAnchor.maxY && localPt.y <= parent.playerRectInAnchor.maxY + 46 {
                            return true
                        }
                    }
                    // 3. At-top ScrollView handoff across the upper 70% of the page.
                    if hasScrollView && localPt.y <= h * 0.70 {
                        return true
                    }
                    return false
                }
                // Full-width generous top band covering grabber bar + player top + right-column tab bar (`相关推荐 | 评论 | 选集`).
                if localPt.y <= 128 {
                    return true
                }
                // Inside the player frame below the top band: only center 44% upper half (keeps outer brightness/volume flanks free).
                if parent.playerRectInAnchor.width > 10 && parent.playerRectInAnchor.contains(localPt) {
                    let relX = (localPt.x - parent.playerRectInAnchor.minX) / max(parent.playerRectInAnchor.width, 1)
                    let relY = (localPt.y - parent.playerRectInAnchor.minY) / max(parent.playerRectInAnchor.height, 1)
                    return relX >= 0.28 && relX <= 0.72 && relY <= 0.62
                }
                // At-top scroll handoff in upper region (top 220pt) when enclosing ScrollView is scrolled to top.
                if hasScrollView && localPt.y <= 220 {
                    return true
                }
                return false

            case .fullscreenPlayer:
                if Platform.isPhone {
                    // Keep outer brightness/volume flanks free in iPhone landscape fullscreen.
                    let relX = localPt.x / w
                    if relX >= 0.28 && relX <= 0.72 && localPt.y <= h * 0.56 {
                        return true
                    }
                    return false
                }
                // Full-width top band (safely clear of system bezel above y < 14 in window space) + center upper half.
                if localPt.y <= max(136, h * 0.28) {
                    return true
                }
                let relX = localPt.x / w
                if relX >= 0.28 && relX <= 0.72 && localPt.y <= h * 0.54 {
                    return true
                }
                return false

            case .cinemaRemote:
                // Full-width top band (grabber + topBar + status pill) always eligible.
                if localPt.y <= 148 {
                    return true
                }
                // Landscape left column (poster + title) or portrait upper poster region (exclusions protect scrubber/slider).
                if w > h {
                    return localPt.x < w * 0.44
                } else {
                    return localPt.y <= max(148, h * 0.42)
                }
            }
        }

        // MARK: UIGestureRecognizerDelegate

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard parent.enabled,
                  let anchor = anchorView,
                  let win = anchor.window,
                  touch.window === win,
                  !anchor.isHidden else {
                touchedScrollView = nil
                return false
            }
            if FloatingCenter.shared.isOpen {
                return false
            }
            if win.rootViewController?.presentedViewController != nil {
                return false
            }

            let winPt = touch.location(in: win)
            let safe = win.safeAreaInsets
            let leftGuard = Platform.isPhone ? max(16, safe.left + 6) : 24
            if winPt.x < leftGuard { return false } // Reserve left edge for edge-back / landscape Dynamic Island.
            if Platform.isPhone {
                let topGuard: CGFloat = parent.contextKind == .detailPage ? 34 : max(14, safe.top + 4)
                if winPt.y < topGuard { return false } // Reserve top bezel for Notification/Control Center without blocking grabber bar.
            } else if parent.contextKind == .fullscreenPlayer && winPt.y < 14 {
                return false // Reserve top edge for iPadOS Control Center / multitasking.
            }

            if isExcludedTouchView(touch.view) || TopPullExclusionRegistry.shared.contains(windowPoint: winPt, in: win) {
                return false
            }

            let localPt = anchor.convert(winPt, from: win)
            let sv = enclosingVerticalScrollView(from: touch.view, stoppingAt: win)
            guard acceptsStartPoint(localPt: localPt, bounds: anchor.bounds, hasScrollView: sv != nil) else {
                touchedScrollView = nil
                return false
            }
            touchedScrollView = sv
            return true
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer,
                  let anchor = anchorView,
                  let win = anchor.window else {
                return false
            }
            guard parent.enabled else { return false }
            if FloatingCenter.shared.isOpen || win.rootViewController?.presentedViewController != nil {
                return false
            }
            if AppModel.shared.nowPlaying?.isLongPressFastForwarding == true {
                return false
            }
            if let sv = touchedScrollView {
                // Scrolled down into comments/recommendations: let ScrollView scroll back up naturally.
                if sv.contentOffset.y > -sv.adjustedContentInset.top + 2.0 {
                    return false
                }
            }
            let vel = pan.velocity(in: win)
            return TopPullArbitration.shouldBeginDownwardPull(vx: Double(vel.x), vy: Double(vel.y))
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            false
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            guard parent.enabled else { return false }
            if otherGestureRecognizer is UIScreenEdgePanGestureRecognizer {
                return false
            }
            if otherGestureRecognizer.name == "bilimac.player.pan" {
                return true
            }
            if let sv = touchedScrollView, otherGestureRecognizer === sv.panGestureRecognizer {
                return sv.contentOffset.y <= -sv.adjustedContentInset.top + 2.0
            }
            return false
        }

        @objc func handlePan(_ gr: UIPanGestureRecognizer) {
            guard let win = anchorView?.window else { return }
            let tr = gr.translation(in: win)
            let vy = gr.velocity(in: win).y
            switch gr.state {
            case .began, .changed:
                parent.onDrag(max(0, tr.y))
            case .ended:
                parent.onEnd(max(0, tr.y), vy)
                touchedScrollView = nil
            case .cancelled, .failed:
                parent.onEnd(0, -500)
                touchedScrollView = nil
            default:
                break
            }
        }
    }
}

// MARK: - Subtle Discoverable Grabber & Drag Hint

struct TopPullGrabberBar: View {
    let dragOffset: CGFloat
    var isDarkSurface: Bool = false
    var compactHeight: Bool = false

    var body: some View {
        let pulled = dragOffset > 88
        Capsule()
            .fill(pulled ? Theme.pink : (isDarkSurface ? Color.white.opacity(0.36) : Theme.text3.opacity(0.45)))
            .frame(width: pulled ? 48 : 38, height: 4.5)
            .animation(.spring(response: 0.24, dampingFraction: 0.8), value: pulled)
            .frame(maxWidth: .infinity)
            .frame(height: compactHeight ? 10 : 22)
            .contentShape(Rectangle())
    }
}

struct TopPullHintPill: View {
    let text: String
    let isVisible: Bool
    let crossed: Bool

    var body: some View {
        if isVisible {
            HStack(spacing: 6) {
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .bold))
                Text(text)
                    .font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(crossed ? .black : .white)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(crossed ? Theme.pink : .black.opacity(0.72), in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(crossed ? 0 : 0.16), lineWidth: 1))
            .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
            .padding(.top, Platform.isPhone ? 12 : 26)
            .transition(.opacity.combined(with: .scale(scale: 0.92)))
            .allowsHitTesting(false)
        }
    }
}
#endif
