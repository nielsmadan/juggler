//
//  WindowAccessor.swift
//  Juggler
//

import SwiftUI

/// Reports the `NSWindow` hosting this SwiftUI view, so a view can gate its shortcut context
/// on its own window being key.
struct WindowAccessor: NSViewRepresentable {
    let onResolve: (NSWindow?, Bool) -> Void

    func makeNSView(context _: Context) -> ObservingView {
        let view = ObservingView()
        view.onResolve = onResolve
        return view
    }

    func updateNSView(_ nsView: ObservingView, context _: Context) {
        nsView.onResolve = onResolve
        nsView.scheduleReport()
    }

    static func dismantleNSView(_ nsView: ObservingView, coordinator _: ()) {
        nsView.onResolve = nil
        NotificationCenter.default.removeObserver(nsView)
    }

    final class ObservingView: NSView {
        var onResolve: ((NSWindow?, Bool) -> Void)?
        private weak var lastWindow: NSWindow?
        private var lastKey = false
        private var reportPending = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
                NotificationCenter.default.removeObserver(self, name: name, object: nil)
                if let window {
                    NotificationCenter.default.addObserver(self, selector: #selector(keyStateChanged),
                                                           name: name, object: window)
                }
            }
            scheduleReport()
        }

        override func hitTest(_: NSPoint) -> NSView? { nil }

        func scheduleReport() {
            guard !reportPending else { return }
            reportPending = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                reportPending = false
                report()
            }
        }

        @objc private func keyStateChanged(_: Notification) {
            scheduleReport()
        }

        private func report() {
            let isKey = window?.isKeyWindow == true
            guard lastWindow !== window || lastKey != isKey else { return }
            lastWindow = window
            lastKey = isKey
            onResolve?(window, isKey)
        }
    }
}
