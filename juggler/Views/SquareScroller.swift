import AppKit
import SwiftUI

final class SquareScroller: NSScroller {
    override static var isCompatibleWithOverlayScrollers: Bool { true }

    private var drawingColor: NSColor {
        switch knobStyle {
        case .light: .white
        case .dark: .black
        case .default: .labelColor
        @unknown default: .labelColor
        }
    }

    private var increasesContrast: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ||
            [
                .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua,
                .accessibilityHighContrastVibrantLight, .accessibilityHighContrastVibrantDark
            ].contains(effectiveAppearance.name)
    }

    override func drawKnob() {
        drawKnob(increasedContrast: increasesContrast)
    }

    func drawKnob(increasedContrast: Bool) {
        let knob = rect(for: .knob)
        guard isEnabled, !knob.isEmpty else { return }
        drawingColor.withAlphaComponent(increasedContrast ? 0.9 : 0.5).setFill()
        NSBezierPath(rect: knob).fill()
    }

    override func drawKnobSlot(in slotRect: NSRect, highlight: Bool) {
        drawKnobSlot(in: slotRect, highlight: highlight, increasedContrast: increasesContrast)
    }

    func drawKnobSlot(in slotRect: NSRect, highlight: Bool, increasedContrast: Bool) {
        let slot = rect(for: .knobSlot).intersection(slotRect)
        guard !slot.isEmpty else { return }
        let opacity: CGFloat = if increasedContrast {
            highlight ? 0.35 : 0.2
        } else {
            highlight ? 0.14 : 0.08
        }
        drawingColor.withAlphaComponent(opacity).setFill()
        NSBezierPath(rect: slot).fill()
    }

    static func install(in root: NSView) {
        var views = [root]
        while let view = views.popLast() {
            if let scrollView = view as? NSScrollView {
                installScrollers(in: scrollView)
            }
            views.append(contentsOf: view.subviews)
        }
    }

    private static func installScrollers(in scrollView: NSScrollView) {
        if scrollView.hasVerticalScroller, let scroller = scrollView.verticalScroller, !(scroller is SquareScroller) {
            scrollView.verticalScroller = replacement(for: scroller)
        }
        if scrollView.hasHorizontalScroller, let scroller = scrollView.horizontalScroller,
           !(scroller is SquareScroller) {
            scrollView.horizontalScroller = replacement(for: scroller)
        }
    }

    private static func replacement(for scroller: NSScroller) -> SquareScroller {
        let replacement = SquareScroller(frame: scroller.frame)
        replacement.controlSize = scroller.controlSize
        replacement.autoresizingMask = scroller.autoresizingMask
        replacement.doubleValue = scroller.doubleValue
        replacement.knobProportion = scroller.knobProportion
        replacement.isEnabled = scroller.isEnabled
        replacement.isHidden = scroller.isHidden
        replacement.alphaValue = scroller.alphaValue
        return replacement
    }
}

extension View {
    func squareWindowScrollbars() -> some View {
        background(ScrollbarInstallationMarker().allowsHitTesting(false).accessibilityHidden(true))
    }
}

private struct ScrollbarInstallationMarker: NSViewRepresentable {
    func makeNSView(context _: Context) -> ScrollbarInstallationView {
        ScrollbarInstallationView()
    }

    func updateNSView(_ nsView: ScrollbarInstallationView, context _: Context) {
        nsView.scheduleInstallation()
    }
}

private final class ScrollbarInstallationView: NSView {
    private var installation: WindowScrollbarInstallation?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        installation = window.map(WindowScrollbarInstallation.installation(for:))
        scheduleInstallation()
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        scheduleInstallation()
    }

    override func layout() {
        super.layout()
        scheduleInstallation()
    }

    override func hitTest(_: NSPoint) -> NSView? { nil }

    func scheduleInstallation() {
        installation?.scheduleInstallation()
    }
}

private final class WindowScrollbarInstallation: NSObject {
    private static let installations = NSMapTable<NSWindow, WindowScrollbarInstallation>.weakToWeakObjects()

    private weak var window: NSWindow?
    private var installationPending = false

    static func installation(for window: NSWindow) -> WindowScrollbarInstallation {
        if let existing = installations.object(forKey: window) { return existing }
        let installation = WindowScrollbarInstallation(window: window)
        installations.setObject(installation, forKey: window)
        return installation
    }

    private init(window: NSWindow) {
        self.window = window
        super.init()
        // Descendants can recreate scrollers without updating the marker.
        NotificationCenter.default.addObserver(self, selector: #selector(windowDidUpdate),
                                               name: NSWindow.didUpdateNotification, object: window)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func windowDidUpdate(_: Notification) {
        scheduleInstallation()
    }

    func scheduleInstallation() {
        guard window != nil, !installationPending else { return }
        installationPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            installationPending = false
            guard let root = window?.contentView else { return }
            SquareScroller.install(in: root)
        }
    }
}
