// TrafficJamDemo — test harness for TrafficLightsView (from the TrafficJam library),
// which hosts the window's real traffic-light buttons in a movable view, the way
// iPhone Mirroring does for its hover chrome. This file is only the demo window:
// a bar that slides out on any edge, plus switches for the view's options.
//
// Run:  swift run TrafficJamDemo
// Private AppKit API — for experimentation only.

import AppKit
import TrafficJam

// MARK: - Root view (layout + chrome animation)

final class RootView: NSView {
    static let defaultThickness: CGFloat = 44
    var thickness: CGFloat = RootView.defaultThickness { didSet { needsLayout = true } }
    let chrome = NSVisualEffectView()
    let screen = NSView()
    var chromeShown = false
    var edge: ChromeEdge = .top { didSet { needsLayout = true } }
    var onHoverChange: ((Bool) -> Void)?
    private var area: NSTrackingArea?

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true

        chrome.material = .titlebar
        chrome.blendingMode = .behindWindow
        chrome.state = .active
        chrome.wantsLayer = true
        chrome.layer?.cornerRadius = 14
        chrome.alphaValue = 0
        addSubview(chrome)

        screen.wantsLayer = true
        screen.layer?.cornerRadius = 14
        screen.layer?.backgroundColor = NSColor(calibratedRed: 0.10, green: 0.12, blue: 0.20, alpha: 1).cgColor
        addSubview(screen) // above chrome, so the chrome slides out from behind it
    }
    required init?(coder: NSCoder) { fatalError() }

    /// The bar overlaps the screen by 14pt so the rounded screen corners sit on it;
    /// hidden, it is shifted by its own thickness so it sits entirely behind the screen.
    private func chromeFrame(shown: Bool) -> NSRect {
        let t = thickness, full = t + 14, w = bounds.width, h = bounds.height
        // With "Reduce motion" on the bar stays put and only fades.
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let slide: CGFloat = shown || reduceMotion ? 0 : t
        switch edge {
        case .top:    return NSRect(x: 0, y: slide, width: w, height: full)
        case .bottom: return NSRect(x: 0, y: h - full - slide, width: w, height: full)
        case .left:   return NSRect(x: slide, y: 0, width: full, height: h)
        case .right:  return NSRect(x: w - full - slide, y: 0, width: full, height: h)
        }
    }

    private func screenFrame() -> NSRect {
        let t = thickness, w = bounds.width, h = bounds.height
        switch edge {
        case .top:    return NSRect(x: 0, y: t, width: w, height: h - t)
        case .bottom: return NSRect(x: 0, y: 0, width: w, height: h - t)
        case .left:   return NSRect(x: t, y: 0, width: w - t, height: h)
        case .right:  return NSRect(x: 0, y: 0, width: w - t, height: h)
        }
    }

    override func layout() {
        super.layout()
        screen.frame = screenFrame()
        chrome.frame = chromeFrame(shown: chromeShown)
    }

    func setChrome(shown: Bool) {
        guard shown != chromeShown else { return }
        chromeShown = shown
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.28
            ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            ctx.allowsImplicitAnimation = true
            chrome.animator().frame = chromeFrame(shown: shown)
            chrome.animator().alphaValue = shown ? 1 : 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated { self?.window?.invalidateShadow() }
        })
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let a = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(a)
        area = a
    }
    override func mouseEntered(with event: NSEvent) { onHoverChange?(true) }
    override func mouseExited(with event: NSEvent) { onHoverChange?(false) }
}

// MARK: - App

enum ChromeEdge: Int, CaseIterable {
    case top, bottom, left, right
    var title: String { ["Buttons on top", "Buttons on bottom", "Buttons on left", "Buttons on right"][rawValue] }
    var isVertical: Bool { self == .left || self == .right }
}

enum InteractionTarget: Int, CaseIterable {
    case none, chrome, stack, zoomButton
    var title: String {
        switch self {
        case .none: return "No interaction (control case)"
        case .chrome: return "Interaction on chrome container"
        case .stack: return "Interaction on TrafficLightsView"
        case .zoomButton: return "Interaction on zoom button itself"
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var window: NSWindow!
    let root = RootView(frame: NSRect(x: 0, y: 0, width: 360, height: 640 + RootView.defaultThickness))
    let lights = TrafficLightsView()

    let status = NSTextField(wrappingLabelWithString: "")
    let keepVisible = NSButton(checkboxWithTitle: "Keep chrome visible", target: nil, action: nil)
    let glyphs = NSButton(checkboxWithTitle: "Answer _mouseInGroup: (hover glyphs)", target: nil, action: nil)
    let popup = NSPopUpButton()
    let edgePopup = NSPopUpButton()
    var stackConstraints: [NSLayoutConstraint] = []
    let allowVertical = NSButton(checkboxWithTitle: "Allow vertical buttons", target: nil, action: nil)
    let thicknessSlider = NSSlider(value: 44, minValue: 44, maxValue: 120, target: nil, action: nil)
    let thicknessLabel = NSTextField(labelWithString: "")
    static let barMargin: CGFloat = 8
    let hideFSBar = NSButton(checkboxWithTitle: "Hide full-screen titlebar bar", target: nil, action: nil)
    let recordToggle = NSButton(checkboxWithTitle: "Record this window", target: nil, action: nil)
    var recordingText = "off"
    /// A WindowRecorder (macOS 12.3+); untyped so the class still loads on 10.15.
    var recorder: AnyObject?

    var mouseInside = false
    var lastWanted = Date.distantPast
    var lastStatus = ""

    func applicationDidFinishLaunching(_ note: Notification) {
        buildMenu()

        window = NSWindow(contentRect: root.frame,
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isOpaque = false
        window.backgroundColor = .clear
        window.isMovableByWindowBackground = true
        window.title = "TrafficJamDemo"
        window.delegate = self
        window.contentView = root
        window.contentMinSize = NSSize(width: 300, height: 400)
        window.center()

        lights.onEvent = { print($0 + "\n---"); fflush(stdout) }
        lights.zoomPopoverHost = .view(root.chrome)
        root.chrome.addSubview(lights) // the view adopts the buttons once it is in the window
        applyEdge(.top, resizeWindow: false)
        buildControls()
        // Start with the bar on another edge: `TrafficJamDemo -edge left|right|bottom`.
        let edgeNames: [String: ChromeEdge] = ["top": .top, "bottom": .bottom, "left": .left, "right": .right]
        if let name = UserDefaults.standard.string(forKey: "edge"), let edge = edgeNames[name], edge != .top {
            edgePopup.selectItem(at: edge.rawValue)
            applyEdge(edge, resizeWindow: false) // nothing laid out yet to keep the size of
        }

        root.onHoverChange = { [weak self] inside in self?.mouseInside = inside }
        Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }

        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        // `TrafficJamDemo -record YES` starts recording right away, as the checkbox does.
        if UserDefaults.standard.bool(forKey: "record") {
            recordToggle.state = .on
            recordChanged()
        }
    }

    /// Puts the bar on the given edge: horizontal row for top/bottom, vertical
    /// column for left/right, centred in the visible part of the bar.
    func applyEdge(_ edge: ChromeEdge, resizeWindow: Bool) {
        // Side bars: the lights go horizontal as soon as the bar is wide enough for
        // a row. If vertical is disallowed, the bar must be at least that wide.
        var t = CGFloat(thicknessSlider.doubleValue.rounded())
        let allowsVertical = allowVertical.state == .on
        let sameEdge = edge == root.edge
        let rowWidth = lights.horizontalSize.width + 2 * Self.barMargin
        if edge.isVertical && !allowsVertical { t = max(t, rowWidth) }
        thicknessSlider.doubleValue = Double(t)
        thicknessLabel.stringValue = "Bar thickness: \(Int(t)) pt (row needs \(Int(rowWidth)))"
        if resizeWindow {
            // Keep the "screen" the same size; only the bar moves to another side.
            let screenSize = root.screen.frame.size
            window.setContentSize(edge.isVertical
                ? NSSize(width: screenSize.width + t, height: screenSize.height)
                : NSSize(width: screenSize.width, height: screenSize.height + t))
        }
        root.thickness = t
        root.edge = edge

        NSLayoutConstraint.deactivate(stackConstraints)
        let c = root.chrome
        switch edge {
        case .top:
            stackConstraints = [lights.leftAnchor.constraint(equalTo: c.leftAnchor, constant: 14),
                                lights.centerYAnchor.constraint(equalTo: c.topAnchor, constant: t / 2)]
        case .bottom:
            stackConstraints = [lights.leftAnchor.constraint(equalTo: c.leftAnchor, constant: 14),
                                lights.centerYAnchor.constraint(equalTo: c.bottomAnchor, constant: -t / 2)]
        case .left:
            stackConstraints = [lights.topAnchor.constraint(equalTo: c.topAnchor, constant: 14),
                                lights.centerXAnchor.constraint(equalTo: c.leftAnchor, constant: t / 2)]
        case .right:
            stackConstraints = [lights.topAnchor.constraint(equalTo: c.topAnchor, constant: 14),
                                lights.centerXAnchor.constraint(equalTo: c.rightAnchor, constant: -t / 2)]
        }
        NSLayoutConstraint.activate(stackConstraints)

        // The view never animates by itself; the host chooses. Here: glide between
        // row and column while the bar stays on the same edge, but apply instantly
        // when the bar jumps to another edge.
        let changes = {
            self.lights.allowsVerticalLayout = allowsVertical
            self.lights.availableWidth = edge.isVertical ? t - 2 * Self.barMargin : nil
        }
        if sameEdge { lights.animateLayout(changes) } else { changes() }
        lights.dismissZoomPopover(animated: false)
        window.invalidateShadow()
    }

    func applyTarget(_ t: InteractionTarget) {
        switch t {
        case .none: lights.zoomPopoverHost = .none
        case .chrome: lights.zoomPopoverHost = .view(root.chrome)
        case .stack: lights.zoomPopoverHost = .lights
        case .zoomButton: lights.zoomPopoverHost = .zoomButton
        }
    }

    func buildControls() {
        for t in InteractionTarget.allCases { popup.addItem(withTitle: t.title) }
        popup.selectItem(at: InteractionTarget.chrome.rawValue)
        popup.target = self; popup.action = #selector(targetChanged)
        for e in ChromeEdge.allCases { edgePopup.addItem(withTitle: e.title) }
        edgePopup.target = self; edgePopup.action = #selector(edgeChanged)
        hideFSBar.state = .on
        hideFSBar.target = self; hideFSBar.action = #selector(hideFSBarChanged)
        allowVertical.state = .on
        allowVertical.target = self; allowVertical.action = #selector(edgeChanged)
        thicknessSlider.target = self; thicknessSlider.action = #selector(edgeChanged)
        thicknessSlider.isContinuous = true
        thicknessSlider.widthAnchor.constraint(equalToConstant: 200).isActive = true
        thicknessLabel.textColor = .white
        thicknessLabel.font = .systemFont(ofSize: 11)
        keepVisible.state = .on
        glyphs.state = .on
        glyphs.target = self; glyphs.action = #selector(glyphsChanged)
        recordToggle.target = self; recordToggle.action = #selector(recordChanged)
        if #unavailable(macOS 12.3) { recordToggle.isEnabled = false; recordingText = "needs macOS 12.3" }

        status.font = .monospacedSystemFont(ofSize: 10.5, weight: .regular)
        status.textColor = .white
        let hint = NSTextField(wrappingLabelWithString:
            "Hover the green button: with an interaction attached the tiling / full-screen popover should appear; with “No interaction” it should not.")
        hint.textColor = NSColor.white.withAlphaComponent(0.7)
        hint.font = .systemFont(ofSize: 11)
        keepVisible.contentTintColor = .white
        for b in [keepVisible, glyphs, hideFSBar, allowVertical, recordToggle] {
            b.attributedTitle = NSAttributedString(string: b.title, attributes: [.foregroundColor: NSColor.white])
        }

        let column = NSStackView(views: [hint, popup, edgePopup, thicknessLabel, thicknessSlider, allowVertical, keepVisible, glyphs, hideFSBar, recordToggle, status])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 12
        column.translatesAutoresizingMaskIntoConstraints = false
        root.screen.addSubview(column)
        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: root.screen.leadingAnchor, constant: 20),
            column.trailingAnchor.constraint(equalTo: root.screen.trailingAnchor, constant: -20),
            column.centerYAnchor.constraint(equalTo: root.screen.centerYAnchor),
        ])
    }

    @objc func targetChanged() { applyTarget(InteractionTarget(rawValue: popup.indexOfSelectedItem) ?? .none) }
    @objc func edgeChanged() {
        applyEdge(ChromeEdge(rawValue: edgePopup.indexOfSelectedItem) ?? .top, resizeWindow: true)
    }
    @objc func glyphsChanged() { lights.showsHoverGlyphs = glyphs.state == .on }
    @objc func hideFSBarChanged() { lights.hidesFullScreenTitlebar = hideFSBar.state == .on }

    /// Records the demo window with ScreenCaptureKit, which makes AppKit show its
    /// recording button; recording it with ⌘⇧5 doesn't.
    @objc func recordChanged() {
        guard #available(macOS 12.3, *) else { return }
        let rec = recorder as? WindowRecorder ?? {
            let r = WindowRecorder()
            r.onChange = { [weak self] state in
                guard let self else { return }
                switch state {
                case .off: self.recordingText = "off"
                case .starting: self.recordingText = "starting…"
                case .recording: self.recordingText = "on"
                case .failed(let message):
                    self.recordingText = "failed: \(message)"
                    self.recordToggle.state = .off
                }
            }
            recorder = r
            return r
        }()
        if recordToggle.state == .on { rec.start(window) } else { rec.stop() }
    }

    // Show/hide the bar; never hide it while the zoom popover is up.
    func tick() {
        let active = lights.isZoomPopoverActive
        let wanted = mouseInside || keepVisible.state == .on || active
        if wanted { lastWanted = Date() }
        if wanted {
            root.setChrome(shown: true)
        } else if Date().timeIntervalSince(lastWanted) > 0.8 {
            root.setChrome(shown: false)
        }

        let buttons = lights.buttons
        let hostName = lights.zoomInteractionView.map { String(describing: type(of: $0)) } ?? "none"
        let supers = Set(buttons.map { $0.superview.map { String(describing: type(of: $0)) } ?? "nil" })
        let text = """
        zoom interaction on: \(hostName)
        popover active    : \(active)
        buttons' superview: \(supers.sorted().joined(separator: ","))
        lights hovering   : \(lights.isHovering)
        chrome shown      : \(root.chromeShown)
        chrome edge       : \(root.edge.title), \(Int(root.thickness)) pt
        lights layout     : \(lights.isVertical ? "vertical" : "horizontal") (available \(lights.availableWidth.map { "\(Int($0))" } ?? "unlimited"), row \(Int(lights.horizontalSize.width)))
        full screen       : \(window.styleMask.contains(.fullScreen))
        re-adoptions      : \(lights.readoptionCount)
        recording         : \(recordingText)
        sharing indicator : \(lights.isSharingIndicatorShown ? "shown (window shared / recorded)" : "none")
        zoom button frame : \(buttons.last.map { NSStringFromRect($0.convert($0.bounds, to: nil)) } ?? "-")
        """
        if text != lastStatus {
            lastStatus = text
            status.stringValue = text
            print(text + "\n---")
            fflush(stdout)
        }
    }

    func buildMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem(); main.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit TrafficJamDemo", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        let winItem = NSMenuItem(); main.addItem(winItem)
        let winMenu = NSMenu(title: "Window")
        winMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        winMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        winMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        winItem.submenu = winMenu
        NSApp.mainMenu = main
        NSApp.windowsMenu = winMenu
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
