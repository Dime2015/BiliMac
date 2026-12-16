import SwiftUI

/// Self-drawn menus and panels, used instead of NSMenu / NSPopover so everything matches the app.
///
/// A view attaches `.floatingPanel(...)`; while presented it registers its frame and content with
/// `FloatingCenter`, and the layer applied once at the window root (`floatingLayer()`) draws the panel
/// above everything, so panels are never clipped by rounded page panels or scroll views.
///
/// This used to be an anchor preference read at the root. Every list in the window (cards, comments)
/// then had to combine that preference on each update, which was about a third of every page switch,
/// even with no menu open. Now a closed panel costs nothing and only the root layer observes the center.
enum FloatingPlacement {
    enum Align { case leading, center, trailing }
    case below(Align)
    case above(Align)
    /// To the left of the anchor, bottoms aligned (精选's action rail).
    case left
}

struct FloatingItem: Identifiable {
    let id: String
    /// The anchor view's frame in the root layer's coordinate space.
    var rect: CGRect
    let placement: FloatingPlacement
    var content: AnyView
    var dismiss: () -> Void
}

@MainActor
final class FloatingCenter: ObservableObject {
    static let shared = FloatingCenter()
    static let space = "bilimac.floating"

    /// Registered panels, in the order they opened.
    private var entries: [FloatingItem] = []
    /// What the root layer draws: panels whose frame is known.
    @Published private(set) var items: [FloatingItem] = []
    var containerSize: CGSize = .zero
    var containerSafeInsets: EdgeInsets = .init()
    var keyboardHeight: CGFloat = 0
    var maxPanelWidth: CGFloat {
        guard containerSize.width > 0 else { return .infinity }
        let usable = containerSize.width - containerSafeInsets.leading - containerSafeInsets.trailing - 20
        return max(220, usable)
    }
    var maxPanelHeight: CGFloat {
        guard containerSize.height > 0 else { return .infinity }
        let bottomMargin = max(containerSafeInsets.bottom, keyboardHeight)
        let usable = containerSize.height - containerSafeInsets.top - bottomMargin - 24
        return max(160, usable)
    }
    private var publishQueued = false

    var isOpen: Bool { !entries.isEmpty }
    func dismissAll() { entries.forEach { $0.dismiss() } }

    /// Called while a presented source renders, so its content stays live. Publishing waits for the
    /// end of the current update (changing published state in the middle of one isn't allowed).
    fileprivate func stage(id: String, placement: FloatingPlacement, content: AnyView, dismiss: @escaping () -> Void) {
        if let i = entries.firstIndex(where: { $0.id == id }) {
            entries[i].content = content
            entries[i].dismiss = dismiss
        } else {
            entries.append(FloatingItem(id: id, rect: .null, placement: placement, content: content, dismiss: dismiss))
        }
        queuePublish()
    }

    fileprivate func move(id: String, to rect: CGRect) {
        guard let i = entries.firstIndex(where: { $0.id == id }), entries[i].rect != rect else { return }
        entries[i].rect = rect
        queuePublish()
    }

    fileprivate func remove(id: String) {
        entries.removeAll { $0.id == id }
        queuePublish()
    }

    private func queuePublish() {
        guard !publishQueued else { return }
        publishQueued = true
        DispatchQueue.main.async { [self] in
            publishQueued = false
            items = entries.filter { !$0.rect.isNull }
        }
    }
}

/// Present only while its panel is open (see `floatingPanel`).
private struct FloatingSource: View {
    let id: String
    let placement: FloatingPlacement
    let content: AnyView
    let dismiss: () -> Void

    var body: some View {
        let _ = FloatingCenter.shared.stage(id: id, placement: placement, content: content, dismiss: dismiss)
        Color.clear
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(FloatingCenter.space)) } action: { r in
                FloatingCenter.shared.move(id: id, to: r)
            }
            .onDisappear { FloatingCenter.shared.remove(id: id) }
    }
}

extension View {
    @ViewBuilder
    func floatingPanel<C: View>(id: String, isPresented: Binding<Bool>, placement: FloatingPlacement = .below(.leading),
                                phoneSheet: Bool = false,
                                @ViewBuilder content: @escaping () -> C) -> some View {
        #if os(iOS)
        if Platform.isPhone && phoneSheet {
            sheet(isPresented: isPresented) {
                ScrollView {
                    content()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                }
                .scrollDismissesKeyboard(.interactively)
                .background(Theme.menu.ignoresSafeArea())
                .foregroundStyle(Theme.text)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
        } else {
            background {
                if isPresented.wrappedValue {
                    FloatingSource(id: id, placement: placement, content: AnyView(content()),
                                   dismiss: { withAnimation(Motion.exit) { isPresented.wrappedValue = false } })
                }
            }
        }
        #else
        background {
            if isPresented.wrappedValue {
                FloatingSource(id: id, placement: placement, content: AnyView(content()),
                               dismiss: { withAnimation(Motion.exit) { isPresented.wrappedValue = false } })
            }
        }
        #endif
    }

    /// Apply once at the window root.
    func floatingLayer() -> some View {
        coordinateSpace(.named(FloatingCenter.space))
            .overlay { FloatingLayer(center: FloatingCenter.shared) }
    }
}

private struct FloatingLayer: View {
    @ObservedObject var center: FloatingCenter
    #if os(iOS)
    @State private var keyboardHeight: CGFloat = 0
    #endif

    var body: some View {
        let items = center.items
        GeometryReader { geo in
            let safe = geo.safeAreaInsets
            let kb: CGFloat = {
                #if os(iOS)
                return keyboardHeight
                #else
                return 0
                #endif
            }()
            let _ = {
                center.containerSize = geo.size
                center.containerSafeInsets = safe
                center.keyboardHeight = kb
            }()
            ZStack(alignment: .topLeading) {
                if !items.isEmpty {
                    // Outside clicks close panels; the anchors themselves stay clickable (toggle buttons, search field).
                    Color.black.opacity(0.001)
                        .contentShape(Path { p in
                            p.addRect(CGRect(origin: .zero, size: geo.size))
                            for i in items { p.addRect(i.rect) }
                        }, eoFill: true)
                        .onTapGesture {
                            items.forEach { $0.dismiss() }
                            #if os(iOS)
                            Platform.endEditing()
                            #endif
                        }
                }
                ForEach(items) { item in
                    FloatingPlaced(item: item, rect: item.rect, bounds: geo.size, safeInsets: safe, keyboardHeight: kb)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
        #if os(iOS)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { n in
            guard let frame = n.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
                  let screen = Platform.mainWindowScene?.screen ?? Platform.activeWindowScene?.screen else { return }
            let overlap = max(0, screen.bounds.maxY - frame.minY)
            keyboardHeight = overlap
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboardHeight = 0
        }
        #endif
    }
}

private struct FloatingPlaced: View {
    let item: FloatingItem
    let rect: CGRect
    let bounds: CGSize
    let safeInsets: EdgeInsets
    let keyboardHeight: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false
    private let gap: CGFloat = 8
    private let margin: CGFloat = 8

    private var minXBound: CGFloat { max(margin, safeInsets.leading + margin) }
    private var maxXBound: CGFloat { max(minXBound + 160, bounds.width - max(margin, safeInsets.trailing + margin)) }
    private var minYBound: CGFloat { max(margin, safeInsets.top + margin) }
    private var maxYBound: CGFloat {
        let bottomPad = max(margin, safeInsets.bottom + margin, keyboardHeight + margin)
        return max(minYBound + 140, bounds.height - bottomPad)
    }

    var body: some View {
        let availW = max(200, maxXBound - minXBound)
        let availH: CGFloat = {
            switch item.placement {
            case .below:
                return max(160, maxYBound - (rect.maxY + gap))
            case .above:
                return max(160, (rect.minY - gap) - minYBound)
            case .left:
                return max(160, maxYBound - minYBound)
            }
        }()
        Group {
            #if os(iOS)
            if Platform.isPhone {
                ViewThatFits(in: .vertical) {
                    item.content
                        .frame(maxWidth: availW)
                        .fixedSize()
                    ScrollView(.vertical, showsIndicators: true) {
                        item.content
                            .frame(maxWidth: availW)
                    }
                    .frame(maxWidth: availW, maxHeight: availH)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .shadow(color: Theme.shadow, radius: 20, y: 10)
                }
            } else {
                item.content
                    .frame(maxWidth: availW, maxHeight: availH)
                    .fixedSize()
            }
            #else
            item.content
                .frame(maxWidth: availW, maxHeight: availH)
                .fixedSize()
            #endif
        }
        .alignmentGuide(.leading) { d in -x(d.width) }
        .alignmentGuide(.top) { d in -y(d.height) }
        .scaleEffect(shown ? 1 : (reduceMotion ? 1 : 0.94), anchor: scaleAnchor)
        .opacity(shown ? 1 : 0)
        .onAppear { withAnimation(reduceMotion ? .easeOut(duration: 0.12) : Motion.popover) { shown = true } }
    }

    private func clampX(_ x: CGFloat, _ w: CGFloat) -> CGFloat {
        let hi = max(minXBound, maxXBound - w)
        return min(max(x, minXBound), hi)
    }
    private func clampY(_ y: CGFloat, _ h: CGFloat) -> CGFloat {
        let hi = max(minYBound, maxYBound - h)
        return min(max(y, minYBound), hi)
    }

    private func x(_ w: CGFloat) -> CGFloat {
        switch item.placement {
        case .below(let a), .above(let a):
            switch a {
            case .leading: return clampX(rect.minX, w)
            case .center: return clampX(rect.midX - w / 2, w)
            case .trailing: return clampX(rect.maxX - w, w)
            }
        case .left: return clampX(rect.minX - gap - w, w)
        }
    }

    private func y(_ h: CGFloat) -> CGFloat {
        switch item.placement {
        case .below: return clampY(rect.maxY + gap, h)
        case .above: return clampY(rect.minY - gap - h, h)
        case .left: return clampY(rect.maxY - h, h)
        }
    }

    private var scaleAnchor: UnitPoint {
        switch item.placement {
        case .below(let a): return a == .leading ? .topLeading : a == .trailing ? .topTrailing : .top
        case .above(let a): return a == .leading ? .bottomLeading : a == .trailing ? .bottomTrailing : .bottom
        case .left: return .bottomTrailing
        }
    }
}

// MARK: - Panel chrome and rows

struct MenuSurface<Content: View>: View {
    var width: CGFloat? = nil
    @ViewBuilder var content: () -> Content
    var body: some View {
        let cap = FloatingCenter.shared.maxPanelWidth
        let resolved = width.map { min($0, cap) }
        VStack(alignment: .leading, spacing: 0) { content() }
            .padding(4)
            .frame(width: resolved, alignment: .leading)
            .frame(maxWidth: cap, alignment: .leading)
            .background(Theme.menu, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.text.opacity(0.07)))
            .shadow(color: Theme.shadow, radius: 24, y: 12)
            .foregroundStyle(Theme.text)
    }
}

struct MenuRow: View {
    let title: String
    var icon: String? = nil
    var detail: String? = nil
    var selected = false
    var enabled = true
    var highlighted = false
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                if let icon {
                    Image(systemName: icon).font(.system(size: 13, weight: .medium)).frame(width: 18)
                        .foregroundStyle(enabled ? Theme.text2 : Theme.text3)
                }
                Text(title).font(.system(size: 13.5, weight: selected ? .bold : .regular))
                    .foregroundStyle(selected ? Theme.pink : (enabled ? Theme.text : Theme.text3))
                    .lineLimit(1)
                Spacer(minLength: 16)
                if let detail { Text(detail).font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.pink) }
                if selected { Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.pink) }
            }
            .padding(.horizontal, 10)
            .frame(height: Platform.isIOS ? 42 : 34)
            .background((hover || highlighted) && enabled ? Theme.menuHover : .clear, in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .disabled(!enabled)
        .onHover { hover = $0 }
    }
}

struct MenuDivider: View {
    var body: some View { Rectangle().fill(Theme.text.opacity(0.08)).frame(height: 1).padding(.vertical, 4).padding(.horizontal, 6) }
}

struct MenuHeader: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 11.5, weight: .bold)).foregroundStyle(Theme.text3)
            .padding(.horizontal, 10).padding(.top, 6).padding(.bottom, 4)
    }
}
