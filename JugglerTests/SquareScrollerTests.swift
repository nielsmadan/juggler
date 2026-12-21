import AppKit
@testable import Juggler
import SwiftUI
import Testing

nonisolated enum ScrollSurface: CaseIterable, Sendable {
    case scrollView
    case list
    case form

    @MainActor @ViewBuilder
    var content: some View {
        switch self {
        case .scrollView:
            ScrollView { VStack { ForEach(0 ..< 20) { Text("Row \($0)") } } }
        case .list:
            List(0 ..< 20) { Text("List \($0)") }
        case .form:
            Form { ForEach(0 ..< 20) { Text("Form \($0)") } }
                .formStyle(.grouped)
        }
    }
}

@Observable
private final class ScrollSurfaceState {
    var showsHorizontal = false
}

private struct ChangingScrollSurface: View {
    let state: ScrollSurfaceState

    var body: some View {
        if state.showsHorizontal {
            ScrollView(.horizontal) {
                HStack { ForEach(0 ..< 20) { Text("Item \($0)").frame(width: 100) } }
            }
        } else {
            ScrollSurface.list.content
        }
    }
}

@Suite("Square scrollbars", .serialized)
@MainActor
struct SquareScrollerTests {
    @Test(arguments: [NSScroller.Style.legacy, .overlay])
    func installationPreservesNativeScrolling(style: NSScroller.Style) throws {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        scroll.scrollerStyle = style
        scroll.scrollerKnobStyle = .light
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 800))
        scroll.contentView.scroll(to: NSPoint(x: 60, y: 120))
        scroll.reflectScrolledClipView(scroll.contentView)

        let oldScrollers = try [#require(scroll.verticalScroller), #require(scroll.horizontalScroller)]
        oldScrollers[0].alphaValue = 0.6
        let expected = oldScrollers.map {
            (size: $0.controlSize, knobStyle: $0.knobStyle, value: $0.doubleValue,
             proportion: $0.knobProportion, action: $0.action, alpha: $0.alphaValue)
        }
        let bounds = scroll.contentView.bounds
        SquareScroller.install(in: scroll)

        let styled = try [#require(scroll.verticalScroller), #require(scroll.horizontalScroller)]
        #expect(scroll.contentView.bounds == bounds)
        #expect(scroll.scrollerStyle == style)
        #expect(scroll.autohidesScrollers)
        for (scroller, original) in zip(styled, expected) {
            #expect(scroller is SquareScroller)
            #expect(scroller.controlSize == original.size)
            #expect(scroller.knobStyle == original.knobStyle)
            #expect(scroller.doubleValue == original.value)
            #expect(scroller.knobProportion == original.proportion)
            #expect(scroller.target === scroll)
            #expect(scroller.action == original.action)
            #expect(scroller.alphaValue == original.alpha)
        }

        SquareScroller.install(in: scroll)
        #expect(scroll.verticalScroller === styled[0])
        #expect(scroll.horizontalScroller === styled[1])
    }

    @Test func installationFollowsNativeScrollerVisibilityAndStyleChanges() throws {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        scroll.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 800))
        scroll.scrollerStyle = .overlay
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        SquareScroller.install(in: scroll)
        #expect(scroll.verticalScroller is SquareScroller)
        #expect(scroll.hasHorizontalScroller == false)

        scroll.hasHorizontalScroller = true
        SquareScroller.install(in: scroll)
        #expect(scroll.horizontalScroller is SquareScroller)
        scroll.scrollerStyle = .legacy
        #expect(scroll.verticalScroller is SquareScroller)
        #expect(scroll.verticalScroller?.scrollerStyle == .legacy)
        #expect(scroll.horizontalScroller?.scrollerStyle == .legacy)
        scroll.scrollerStyle = .overlay
        #expect(scroll.verticalScroller?.scrollerStyle == .overlay)
        #expect(scroll.horizontalScroller?.scrollerStyle == .overlay)
    }

    @Test(arguments: [NSScroller.Style.legacy, .overlay])
    func installationPreservesAutohidingOnReplacement(style: NSScroller.Style) throws {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 200, height: 150))
        scroll.scrollerStyle = style
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        let document = NSView(frame: NSRect(x: 0, y: 0, width: 80, height: 80))
        scroll.documentView = document
        scroll.reflectScrolledClipView(scroll.contentView)

        let original = try [#require(scroll.verticalScroller), #require(scroll.horizontalScroller)]
        #expect(original.allSatisfy { $0.isHidden })
        SquareScroller.install(in: scroll)
        let styled = try [#require(scroll.verticalScroller), #require(scroll.horizontalScroller)]
        #expect(styled.allSatisfy { $0 is SquareScroller && $0.isHidden })

        document.frame.size = NSSize(width: 800, height: 800)
        scroll.reflectScrolledClipView(scroll.contentView)
        #expect(styled.allSatisfy { !$0.isHidden && $0.isEnabled })

        document.frame.size = NSSize(width: 80, height: 80)
        scroll.reflectScrolledClipView(scroll.contentView)
        #expect(styled.allSatisfy { $0.isHidden })
    }

    @Test(arguments: [NSScroller.Style.legacy, .overlay], [false, true])
    func knobDrawsSquareCorners(style: NSScroller.Style, horizontal: Bool) throws {
        let scroller = makeScroller(style: style, horizontal: horizontal)
        let bitmap = try render(scroller) { scroller.drawKnob() }
        _ = try squareFillAlpha(in: scroller.rect(for: .knob), bitmap: bitmap)
        #expect(try alphaAt(x: 0, y: 0, in: bitmap) == 0)
    }

    @Test(arguments: [NSScroller.Style.legacy, .overlay], [false, true])
    func trackDrawsSquareCornersWithinClippedSlot(style: NSScroller.Style, horizontal: Bool) throws {
        let scroller = makeScroller(style: style, horizontal: horizontal)
        let slot = scroller.rect(for: .knobSlot).intersection(scroller.bounds)
        let full = try render(scroller) { scroller.drawKnobSlot(in: scroller.bounds, highlight: false) }
        _ = try squareFillAlpha(in: slot, bitmap: full)

        let clippedSlot = slot.insetBy(dx: 2, dy: 2)
        let ordinary = try render(scroller) { scroller.drawKnobSlot(in: clippedSlot, highlight: false) }
        let highlighted = try render(scroller) { scroller.drawKnobSlot(in: clippedSlot, highlight: true) }
        let ordinaryAlpha = try squareFillAlpha(in: clippedSlot, bitmap: ordinary)
        let highlightedAlpha = try squareFillAlpha(in: clippedSlot, bitmap: highlighted)
        #expect(highlightedAlpha > ordinaryAlpha)

        let outside = [
            (Int(floor(clippedSlot.minX)) - 1, Int(clippedSlot.midY)),
            (Int(ceil(clippedSlot.maxX)), Int(clippedSlot.midY)),
            (Int(clippedSlot.midX), Int(floor(clippedSlot.minY)) - 1),
            (Int(clippedSlot.midX), Int(ceil(clippedSlot.maxY)))
        ]
        for bitmap in [ordinary, highlighted] {
            #expect(try outside.allSatisfy { try alphaAt(x: $0.0, y: $0.1, in: bitmap) == 0 })
        }
    }

    @Test func increasedContrastIncreasesScrollbarOpacity() throws {
        let scroller = makeScroller(style: .overlay, horizontal: false)
        let slot = scroller.rect(for: .knobSlot)
        let normalKnob = try render(scroller) { scroller.drawKnob(increasedContrast: false) }
        let normalTrack = try render(scroller) {
            scroller.drawKnobSlot(in: slot, highlight: false, increasedContrast: false)
        }
        let knobAlpha = try squareFillAlpha(in: scroller.rect(for: .knob), bitmap: normalKnob)
        let trackAlpha = try squareFillAlpha(in: slot, bitmap: normalTrack)

        let contrastKnob = try render(scroller) { scroller.drawKnob(increasedContrast: true) }
        let contrastTrack = try render(scroller) {
            scroller.drawKnobSlot(in: slot, highlight: false, increasedContrast: true)
        }
        let contrastKnobAlpha = try squareFillAlpha(in: scroller.rect(for: .knob), bitmap: contrastKnob)
        let contrastTrackAlpha = try squareFillAlpha(in: slot, bitmap: contrastTrack)
        #expect(contrastKnobAlpha > knobAlpha)
        #expect(contrastTrackAlpha > trackAlpha)
    }

    @Test(arguments: ScrollSurface.allCases)
    func windowInstallerStylesAnIndependentlyHostedSurface(surface: ScrollSurface) async throws {
        let (window, hosting) = host(surface.content.squareWindowScrollbars())
        defer { window.close() }
        let scrolls = try await waitForScrollViews(in: hosting) {
            $0.count == 1 && $0.first?.verticalScroller is SquareScroller
        }
        #expect(scrolls.count == 1)
        #expect(scrolls.first?.verticalScroller is SquareScroller)
        #expect(window.isVisible == false)
    }

    @Test func oneWindowInstallerStylesAllSiblingSurfaces() async throws {
        let (window, hosting) = host(
            HStack {
                ScrollSurface.scrollView.content
                ScrollSurface.list.content
                ScrollSurface.form.content
            }
            .squareWindowScrollbars()
        )
        defer { window.close() }
        let scrolls = try await waitForScrollViews(in: hosting) {
            $0.count == 3 && $0.allSatisfy { $0.verticalScroller is SquareScroller }
        }
        #expect(scrolls.count == 3)
        #expect(scrolls.allSatisfy { $0.verticalScroller is SquareScroller })
        #expect(window.isVisible == false)
    }

    @Test func windowInstallerStylesRecreatedDescendantScrollers() async throws {
        let state = ScrollSurfaceState()
        let (window, hosting) = host(ChangingScrollSurface(state: state).squareWindowScrollbars())
        defer { window.close() }
        let initial = try await waitForScrollViews(in: hosting) {
            $0.count == 1 && $0.first?.verticalScroller is SquareScroller
        }
        let original = try #require(initial.first)
        #expect(initial.count == 1)
        #expect(original.verticalScroller is SquareScroller)

        state.showsHorizontal = true
        let recreated = try await waitForScrollViews(in: hosting) {
            $0.count == 1 && $0.first !== original && $0.first?.horizontalScroller is SquareScroller
        }
        #expect(recreated.count == 1)
        #expect(recreated.first !== original)
        #expect(recreated.first?.horizontalScroller is SquareScroller)
        #expect(window.isVisible == false)
    }

    private func makeScroller(style: NSScroller.Style, horizontal: Bool) -> SquareScroller {
        let size = horizontal ? NSSize(width: 120, height: 17) : NSSize(width: 17, height: 120)
        let scroller = SquareScroller(frame: NSRect(origin: .zero, size: size))
        scroller.scrollerStyle = style
        scroller.knobStyle = .dark
        scroller.isEnabled = true
        scroller.doubleValue = 0.5
        scroller.knobProportion = 0.4
        return scroller
    }

    private func render(_ scroller: SquareScroller, draw: () -> Void) throws -> NSBitmapImageRep {
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(scroller.bounds.width), pixelsHigh: Int(scroller.bounds.height),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        let context = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        context.cgContext.clear(scroller.bounds)
        draw()
        return bitmap
    }

    private func alphaAt(x: Int, y: Int, in bitmap: NSBitmapImageRep) throws -> CGFloat {
        try #require((0 ..< bitmap.pixelsWide).contains(x) && (0 ..< bitmap.pixelsHigh).contains(y))
        return try #require(bitmap.colorAt(x: x, y: bitmap.pixelsHigh - 1 - y)).alphaComponent
    }

    private func squareFillAlpha(in rect: NSRect, bitmap: NSBitmapImageRep) throws -> CGFloat {
        try #require(!rect.isEmpty && !rect.isNull)
        let minX = Int(ceil(rect.minX))
        let maxX = Int(floor(rect.maxX)) - 1
        let minY = Int(ceil(rect.minY))
        let maxY = Int(floor(rect.maxY)) - 1
        try #require(minX <= maxX && minY <= maxY)
        let corners = [(minX, minY), (minX, maxY), (maxX, minY), (maxX, maxY)]
        let center = try alphaAt(x: Int(rect.midX), y: Int(rect.midY), in: bitmap)
        #expect(center > 0)
        #expect(try corners.allSatisfy { try alphaAt(x: $0.0, y: $0.1, in: bitmap) == center })
        return center
    }

    private func host(_ content: some View) -> (NSWindow, NSHostingView<AnyView>) {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 180), styleMask: [.titled],
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let hosting = NSHostingView(rootView: AnyView(content.frame(width: 720, height: 180)))
        window.contentView = hosting
        return (window, hosting)
    }

    private func waitForScrollViews(
        in view: NSView, satisfying condition: ([NSScrollView]) -> Bool
    ) async throws -> [NSScrollView] {
        let deadline = ContinuousClock.now + .seconds(3)
        while true {
            view.layoutSubtreeIfNeeded()
            let scrolls = scrollViews(in: view)
            if condition(scrolls) || ContinuousClock.now >= deadline { return scrolls }
            // Hidden hosts do not participate in the normal window update cycle.
            view.window?.update()
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func scrollViews(in view: NSView) -> [NSScrollView] {
        var pending = [view]
        var result: [NSScrollView] = []
        while let next = pending.popLast() {
            if let scroll = next as? NSScrollView { result.append(scroll) }
            pending.append(contentsOf: next.subviews)
        }
        return result
    }
}
