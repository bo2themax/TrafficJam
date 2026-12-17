// TrafficLightsView — the window's real close / minimise / zoom buttons, hosted in
// a view you can place and animate anywhere in the window.
//
// Add the TrafficJam package (or drop this single file into a project). Usage (AppKit):
//
//     let lights = TrafficLightsView()
//     someView.addSubview(lights)               // position with Auto Layout or a frame
//
//     // Optional — in a narrow side bar, stack vertically only when a row won't fit:
//     lights.availableWidth = barWidth - 16     // layout is .automatic by default
//     lights.allowsVerticalLayout = false       // …or never go vertical; the host must
//                                               // then give it `horizontalSize.width`
//
// SwiftUI: `TrafficLights()` (see bottom of file).
//
// The view sizes itself to the buttons. Use one per window and keep it for the
// window's lifetime: it takes the window's own buttons out of the titlebar, so the
// host should hide the titlebar (`.fullSizeContentView`, `titlebarAppearsTransparent`,
// `titleVisibility = .hidden`).
//
// Uses private AppKit API (NSStoplightZoomInteraction, -[NSView _addInteraction:],
// _mouseInGroup:, mouseEnteredOrExited, -[NSWindow setTitlebarAlphaValue:]). Every
// call is guarded with responds(to:), so a missing symbol degrades to "no popover" /
// "no glyphs" rather than crashing — but it is not App Store safe.

import AppKit

public final class TrafficLightsView: NSStackView {

    // MARK: Configuration

    /// Which view carries the interaction that shows the green button's
    /// tiling / full-screen popover on hover.
    public enum ZoomPopoverHost {
        case none
        /// This view (default).
        case lights
        /// The zoom button itself.
        case zoomButton
        /// Another view, e.g. the bar this view sits in. Held weakly.
        case view(NSView)
    }

    public var zoomPopoverHost: ZoomPopoverHost {
        get {
            switch hostKind {
            case .none: return .none
            case .lights: return .lights
            case .zoomButton: return .zoomButton
            case .custom: return customHost.map { .view($0) } ?? .none
            }
        }
        set {
            switch newValue {
            case .none: hostKind = .none; customHost = nil
            case .lights: hostKind = .lights; customHost = nil
            case .zoomButton: hostKind = .zoomButton; customHost = nil
            case .view(let v): hostKind = .custom; customHost = v
            }
            attachZoomInteraction()
        }
    }

    /// How the three buttons are arranged.
    public enum Layout {
        /// Always a row.
        case horizontal
        /// Always a column (unless `allowsVerticalLayout` is false).
        case vertical
        /// A row whenever it fits in `availableWidth`, otherwise a column.
        /// With no `availableWidth` set this is a row.
        case automatic
    }

    public var layout: Layout = .automatic { didSet { updateOrientation() } }

    /// Width the host can give this view, used by `.automatic`. Set it to the
    /// usable width of the bar the view sits in (bar width minus your margins).
    public var availableWidth: CGFloat? { didSet { updateOrientation() } }

    /// When false the buttons are never stacked vertically, whatever `layout` and
    /// `availableWidth` say. The view's size is then always `horizontalSize`, so the
    /// host has to provide at least that width.
    public var allowsVerticalLayout = true { didSet { updateOrientation() } }

    /// Size of the buttons laid out as a row — the minimum the host must provide
    /// for a horizontal layout.
    public var horizontalSize: NSSize {
        let b = buttonSize, n = CGFloat(max(buttons.count, 3))
        return NSSize(width: n * b.width + (n - 1) * spacing, height: b.height)
    }

    /// Size of the buttons laid out as a column.
    public var verticalSize: NSSize {
        let b = buttonSize, n = CGFloat(max(buttons.count, 3))
        return NSSize(width: b.width, height: n * b.height + (n - 1) * spacing)
    }

    /// True when the buttons are currently stacked vertically.
    public var isVertical: Bool { orientation == .vertical }

    /// Show the x / − / arrow glyphs while the mouse is over the group.
    public var showsHoverGlyphs = true { didSet { refreshButtons() } }

    /// Suppress the system titlebar strip that drops down with the menu bar in
    /// full screen (it would otherwise appear empty, since the buttons live here).
    public var hidesFullScreenTitlebar = true { didSet { applyFullScreenTitlebarHiding() } }

    /// Diagnostic messages (re-adoptions, missing private API, …).
    public var onEvent: ((String) -> Void)?

    // MARK: State (read-only)

    /// Close, minimise, zoom — in that order. Empty until the view is in a window.
    public private(set) var buttons: [NSButton] = []
    public private(set) var isHovering = false { didSet { refreshButtons() } }
    /// How many times the buttons had to be taken back from AppKit.
    public private(set) var readoptionCount = 0
    /// True while the zoom popover is showing; don't hide the view while it is.
    public var isZoomPopoverActive: Bool {
        guard let i = interaction, i.responds(to: NSSelectorFromString("active")) else { return false }
        return (i.value(forKey: "active") as? Bool) ?? false
    }
    /// The view the zoom interaction is currently attached to, if any.
    public private(set) weak var zoomInteractionView: NSView?
    /// True while the window is being shared or recorded (e.g. via ScreenCaptureKit).
    /// AppKit then marks the buttons obscured (they draw nothing) and shows its
    /// recording button, pinned here to the window's top-left corner.
    public var isSharingIndicatorShown: Bool {
        let sel = NSSelectorFromString("isObscured")
        guard let cell = buttons.first?.cell, cell.responds(to: sel) else { return false }
        return (cell.value(forKey: "obscured") as? Bool) ?? false
    }

    // MARK: Private

    private enum HostKind { case none, lights, zoomButton, custom }
    private var hostKind = HostKind.lights
    private weak var customHost: NSView?
    private var interaction: NSObject?
    private var hoverArea: NSTrackingArea?
    private var observers: [NSObjectProtocol] = []
    private var timer: Timer?
    private weak var pinnedSharingButton: NSWindow?
    private var sharingButtonObserver: NSObjectProtocol?
    private static let hoverSlop: CGFloat = 4

    // MARK: Init

    public override init(frame: NSRect) {
        super.init(frame: frame)
        commonInit()
    }
    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }
    private var buttonSize: NSSize {
        guard let b = buttons.first, b.frame.width > 0, b.frame.height > 0 else {
            return NSSize(width: 14, height: 14) // standard size until the real buttons are known
        }
        return b.frame.size
    }

    private func updateOrientation() {
        let wantsVertical: Bool
        switch layout {
        case .horizontal: wantsVertical = false
        case .vertical: wantsVertical = true
        case .automatic: wantsVertical = availableWidth.map { $0 < horizontalSize.width } ?? false
        }
        let new: NSUserInterfaceLayoutOrientation = wantsVertical && allowsVerticalLayout ? .vertical : .horizontal
        guard orientation != new else { return }
        dismissZoomPopover(animated: false)

        // Applied directly: the view never animates on its own. The host decides
        // whether and how a change animates (see `animateLayout`).
        orientation = new
        alignment = new == .vertical ? .centerX : .centerY
    }

    /// Opt-in animation, driven by the host. Make layout-affecting changes
    /// (`layout`, `availableWidth`, `allowsVerticalLayout`, or the constraints that
    /// position this view) inside `changes` and the buttons glide to their new
    /// places together with the view. Outside this call nothing animates.
    ///
    /// Applies the changes without animation when the system "Reduce motion"
    /// setting is on, or when the view is not on screen.
    ///
    /// To use your own animation instead, make the same changes inside your own
    /// `NSAnimationContext` group with `allowsImplicitAnimation = true` and call
    /// `layoutSubtreeIfNeeded()` on the container.
    public func animateLayout(duration: TimeInterval = 0.25,
                              timing: CAMediaTimingFunctionName = .easeInEaseOut,
                              _ changes: () -> Void) {
        guard duration > 0, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let window, window.isVisible, let container = superview else {
            changes()
            return
        }
        container.layoutSubtreeIfNeeded() // settle the starting positions first
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = duration
            ctx.timingFunction = CAMediaTimingFunction(name: timing)
            ctx.allowsImplicitAnimation = true
            changes()
            container.layoutSubtreeIfNeeded()
        }
    }

    private func commonInit() {
        orientation = .horizontal
        alignment = .centerY
        spacing = 8
        wantsLayer = true // lets a host-driven layout change animate
        translatesAutoresizingMaskIntoConstraints = false
        setHuggingPriority(.required, for: .horizontal)
        setHuggingPriority(.required, for: .vertical)
    }

    public func dismissZoomPopover(animated: Bool) {
        guard let i = interaction else { return }
        let sel = NSSelectorFromString("dismissAnimated:")
        guard i.responds(to: sel) else { return }
        typealias Fn = @convention(c) (AnyObject, Selector, Bool) -> Void
        unsafeBitCast(i.method(for: sel), to: Fn.self)(i, sel, animated)
    }

    // MARK: Window lifecycle

    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        guard let old = window, old !== newWindow else { return }
        detachZoomInteraction()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        timer?.invalidate()
        timer = nil
        stopPinningSharingButton()
        if hidesFullScreenTitlebar { setFullScreenTitlebar(hidden: false, in: old) }
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }

        buttons = [.closeButton, .miniaturizeButton, .zoomButton].compactMap(window.standardWindowButton)
        adoptButtons(reason: "attach")
        updateOrientation() // real button size is known now
        attachZoomInteraction()
        applyFullScreenTitlebarHiding()

        // AppKit puts the buttons back into its own titlebar (in full screen, a
        // separate titlebar window) around these events, so take them back.
        let nc = NotificationCenter.default
        for name in [NSWindow.willEnterFullScreenNotification, NSWindow.didEnterFullScreenNotification,
                     NSWindow.willExitFullScreenNotification, NSWindow.didExitFullScreenNotification,
                     NSWindow.didResizeNotification, NSWindow.didBecomeKeyNotification] {
            observers.append(nc.addObserver(forName: name, object: window, queue: .main) { [weak self] n in
                let reason = n.name.rawValue
                MainActor.assumeIsolated {
                    self?.adoptButtons(reason: reason)
                    self?.applyFullScreenTitlebarHiding()
                }
            })
        }

        // Safety net for anything no notification covers: buttons reclaimed at
        // another moment, the window moving under a still mouse, and the
        // full-screen titlebar window being created lazily.
        let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.adoptButtons(reason: "poll")
                self?.syncHover()
                self?.applyFullScreenTitlebarHiding()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    // MARK: Adopting the buttons

    /// Moves the buttons (back) into this view if any of them lives elsewhere.
    private func adoptButtons(reason: String) {
        let stolen = buttons.filter { $0.superview !== self }
        if !stolen.isEmpty {
            if reason != "attach" {
                readoptionCount += 1
                let from = Set(stolen.map { b in
                    b.superview.map {
                        "\(type(of: $0)) in \($0.window.map { String(describing: type(of: $0)) } ?? "no window")"
                    } ?? "nil"
                })
                onEvent?("re-adopted \(stolen.count) button(s) [\(reason)] from \(from.sorted().joined(separator: ", "))")
            }
            for b in buttons { b.removeFromSuperview() }
            for b in buttons {
                b.translatesAutoresizingMaskIntoConstraints = false
                addView(b, in: .leading)
            }
        }
        // AppKit also hides / fades them around full-screen transitions.
        for b in buttons {
            if b.isHidden { b.isHidden = false }
            if b.alphaValue != 1 { b.alphaValue = 1 }
            if b.translatesAutoresizingMaskIntoConstraints { b.translatesAutoresizingMaskIntoConstraints = false }
        }
        // After a real transition the buttons may hold a stale hover look.
        if reason != "poll" || !stolen.isEmpty { syncHover(forceRedraw: true) }
    }

    // MARK: Hover glyphs

    /// The buttons ask their superview this to decide whether to draw the glyphs.
    @objc(_mouseInGroup:) private func mouseInGroup(_ button: NSButton) -> Bool {
        showsHoverGlyphs && isHovering
    }

    /// `needsDisplay` alone leaves the glyphs stuck: the widgets cache their hover
    /// look and only re-query `_mouseInGroup:` when told the mouse entered or exited.
    private func refreshButtons() {
        let sel = NSSelectorFromString("mouseEnteredOrExited")
        for b in buttons {
            if b.responds(to: sel) { b.perform(sel) }
            b.needsDisplay = true
        }
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: bounds.insetBy(dx: -Self.hoverSlop, dy: -Self.hoverSlop),
                                  options: [.mouseEnteredAndExited, .activeAlways],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    public override func mouseEntered(with event: NSEvent) { isHovering = true }
    public override func mouseExited(with event: NSEvent) { isHovering = false }

    /// Tracking areas only fire when the mouse moves. When the window moves under a
    /// stationary mouse (e.g. clicking the green button to enter full screen) no exit
    /// event arrives, so recompute hover from the real mouse position.
    private func syncHover(forceRedraw: Bool = false) {
        var inside = false
        if let window, window.isVisible {
            let p = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            inside = bounds.insetBy(dx: -Self.hoverSlop, dy: -Self.hoverSlop).contains(p)
        }
        if inside != isHovering { isHovering = inside } else if forceRedraw { refreshButtons() }
    }

    // MARK: Zoom popover (private NSStoplightZoomInteraction)

    private func detachZoomInteraction() {
        if let i = interaction, let host = zoomInteractionView {
            dismissZoomPopover(animated: false)
            let sel = NSSelectorFromString("_removeInteraction:")
            if host.responds(to: sel) { host.perform(sel, with: i) }
        }
        interaction = nil
        zoomInteractionView = nil
    }

    private func attachZoomInteraction() {
        detachZoomInteraction()
        guard window != nil else { return } // attached once we are in a window

        let host: NSView?
        switch hostKind {
        case .none: host = nil
        case .lights: host = self
        case .zoomButton: host = buttons.last
        case .custom: host = customHost
        }
        guard let host else { return }
        guard let i = (NSClassFromString("NSStoplightZoomInteraction") as? NSObject.Type)?.init() else {
            onEvent?("NSStoplightZoomInteraction not available; no zoom popover")
            return
        }
        let sel = NSSelectorFromString("_addInteraction:")
        guard host.responds(to: sel) else {
            onEvent?("-[NSView _addInteraction:] not available; no zoom popover")
            return
        }
        host.perform(sel, with: i)
        interaction = i
        zoomInteractionView = host
    }

    // MARK: Full-screen titlebar strip

    /// Zeroes the window's titlebar alpha (what iPhone Mirroring does) and the alpha
    /// of the separate titlebar window AppKit slides down with the menu bar.
    ///
    /// Exception: while the window is shared or recorded, AppKit shows the recording
    /// button in a child window whose visibility follows the window's titlebar alpha,
    /// so the titlebar alpha stays 1 then; the full-screen titlebar window is still
    /// hidden.
    private func applyFullScreenTitlebarHiding() {
        guard let window else { return }
        let sharing = isSharingIndicatorShown
        setFullScreenTitlebar(hidden: hidesFullScreenTitlebar, in: window, keepWindowTitlebar: sharing)
        if sharing {
            hideTitlebarSharingIndicator(in: window)
            pinSharingButton(in: window)
        }
    }

    /// AppKit also puts a separate sharing-indicator view in its titlebar. With the
    /// titlebar visible during sharing it would show as a faint grey pill on top of
    /// the recording button.
    private func hideTitlebarSharingIndicator(in window: NSWindow) {
        let sel = NSSelectorFromString("sharingIndicator")
        guard window.responds(to: sel),
              let indicator = window.value(forKey: "sharingIndicator") as? NSView,
              !indicator.isHidden else { return }
        indicator.isHidden = true
    }

    // MARK: Recording button

    /// Inset of the recording button from the window's top-left corner, as in a
    /// standard titlebar.
    private static let sharingButtonInset: CGFloat = 6

    /// While the window is shared or recorded, AppKit shows the recording button (a
    /// purple pill with a menu) in a child window, NSLocalWindowSharingWindow, that it
    /// keeps over the close button and lays out as a row. Wherever the buttons are
    /// here, the pill is pinned to the window's top-left corner instead, where a
    /// standard titlebar shows it. AppKit moves it back whenever the buttons'
    /// geometry changes, so it is re-pinned when it moves.
    private func pinSharingButton(in window: NSWindow) {
        guard let pill = window.childWindows?.first(where: { $0.className.contains("LocalWindowSharingWindow") })
        else { return }
        if pill !== pinnedSharingButton {
            if let o = sharingButtonObserver { NotificationCenter.default.removeObserver(o) }
            pinnedSharingButton = pill
            sharingButtonObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didMoveNotification, object: pill, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let window = self.window else { return }
                    self.pinSharingButton(in: window)
                }
            }
        }
        let inset = Self.sharingButtonInset
        let origin = NSPoint(x: window.frame.minX + inset,
                             y: window.frame.maxY - inset - pill.frame.height)
        if pill.frame.origin != origin { pill.setFrameOrigin(origin) }
    }

    private func stopPinningSharingButton() {
        if let o = sharingButtonObserver { NotificationCenter.default.removeObserver(o) }
        sharingButtonObserver = nil
        pinnedSharingButton = nil
    }

    private func setFullScreenTitlebar(hidden: Bool, in window: NSWindow, keepWindowTitlebar: Bool = false) {
        let sel = NSSelectorFromString("setTitlebarAlphaValue:")
        let getSel = NSSelectorFromString("titlebarAlphaValue")
        if window.responds(to: sel) {
            let target: Double = hidden && !keepWindowTitlebar ? 0 : 1
            var current: Double?
            if window.responds(to: getSel) {
                typealias Get = @convention(c) (AnyObject, Selector) -> Double
                current = unsafeBitCast(window.method(for: getSel), to: Get.self)(window, getSel)
            }
            if current != target {
                typealias Fn = @convention(c) (AnyObject, Selector, Double) -> Void
                unsafeBitCast(window.method(for: sel), to: Fn.self)(window, sel, target)
            }
        }
        let alpha: CGFloat = hidden ? 0 : 1
        for w in NSApp.windows where w.className.contains("ToolbarFullScreenWindow") {
            if w.alphaValue != alpha { w.alphaValue = alpha }
        }
    }
}

// MARK: - SwiftUI

#if canImport(SwiftUI)
import SwiftUI

/// SwiftUI wrapper. Place it like any view; animate it with `.offset` / `.opacity`.
public struct TrafficLights: NSViewRepresentable {
    public var layout: TrafficLightsView.Layout
    public var availableWidth: CGFloat?
    public var allowsVerticalLayout: Bool
    public var showsZoomPopover: Bool
    public var hidesFullScreenTitlebar: Bool

    public init(layout: TrafficLightsView.Layout = .automatic, availableWidth: CGFloat? = nil,
                allowsVerticalLayout: Bool = true, showsZoomPopover: Bool = true,
                hidesFullScreenTitlebar: Bool = true) {
        self.layout = layout
        self.availableWidth = availableWidth
        self.allowsVerticalLayout = allowsVerticalLayout
        self.showsZoomPopover = showsZoomPopover
        self.hidesFullScreenTitlebar = hidesFullScreenTitlebar
    }

    public func makeNSView(context: Context) -> TrafficLightsView { TrafficLightsView() }

    public func updateNSView(_ view: TrafficLightsView, context: Context) {
        if view.layout != layout { view.layout = layout }
        if view.availableWidth != availableWidth { view.availableWidth = availableWidth }
        if view.allowsVerticalLayout != allowsVerticalLayout { view.allowsVerticalLayout = allowsVerticalLayout }
        let wantsPopover = showsZoomPopover
        let hasPopover: Bool
        if case .none = view.zoomPopoverHost { hasPopover = false } else { hasPopover = true }
        if wantsPopover != hasPopover { view.zoomPopoverHost = wantsPopover ? .lights : .none }
        if view.hidesFullScreenTitlebar != hidesFullScreenTitlebar {
            view.hidesFullScreenTitlebar = hidesFullScreenTitlebar
        }
    }
}
#endif
