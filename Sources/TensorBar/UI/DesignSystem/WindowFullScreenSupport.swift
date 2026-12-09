import AppKit
import SwiftUI

/// Configures the hosting macOS `NSWindow` for true native macOS Full Screen (dedicated Space,
/// green traffic-light button, and `⌃⌘F` toggle) even in menu-bar-first apps.
struct WindowFullScreenConfigurator: NSViewRepresentable {
    let onWindowResolved: (NSWindow) -> Void
    let onFullScreenChanged: (Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onFullScreenChanged: onFullScreenChanged)
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            attach(to: view.window, coordinator: context.coordinator)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            attach(to: nsView.window, coordinator: context.coordinator)
        }
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.stopObserving()
    }

    @MainActor
    private func attach(to window: NSWindow?, coordinator: Coordinator) {
        guard let window else { return }

        // Ensure macOS treats this window as a first-class full-screen primary window.
        window.styleMask.insert(.resizable)
        window.collectionBehavior.remove(.fullScreenNone)
        window.collectionBehavior.remove(.fullScreenAuxiliary)
        window.collectionBehavior.insert(.fullScreenPrimary)

        if let zoomButton = window.standardWindowButton(.zoomButton) {
            zoomButton.isEnabled = true
        }

        coordinator.observe(window: window)
        onWindowResolved(window)
        onFullScreenChanged(window.styleMask.contains(.fullScreen))
    }

    @MainActor
    final class Coordinator: NSObject {
        private weak var observedWindow: NSWindow?
        private let onFullScreenChanged: (Bool) -> Void
        private var shortcutMonitor: Any?

        init(onFullScreenChanged: @escaping (Bool) -> Void) {
            self.onFullScreenChanged = onFullScreenChanged
        }

        func observe(window: NSWindow) {
            guard observedWindow !== window else { return }
            stopObserving()
            observedWindow = window

            shortcutMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak window] event in
                guard let window, window.isKeyWindow,
                      event.window == nil || event.window === window,
                      event.modifierFlags.intersection([.control, .command, .shift, .option]) == [.control, .command],
                      event.charactersIgnoringModifiers?.lowercased() == "f"
                else { return event }

                // Handle this before a focused control or a menu key equivalent consumes it.
                if !event.isARepeat {
                    FullScreenController.toggle(window: window)
                }
                return nil
            }

            NotificationCenter.default.addObserver(
                self,
                selector: #selector(handleEnterFullScreen),
                name: NSWindow.didEnterFullScreenNotification,
                object: window
            )
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(handleExitFullScreen),
                name: NSWindow.didExitFullScreenNotification,
                object: window
            )
        }

        func stopObserving() {
            if let shortcutMonitor {
                NSEvent.removeMonitor(shortcutMonitor)
                self.shortcutMonitor = nil
            }
            NotificationCenter.default.removeObserver(self)
            observedWindow = nil
        }

        @objc private func handleEnterFullScreen() {
            onFullScreenChanged(true)
        }

        @objc private func handleExitFullScreen() {
            onFullScreenChanged(false)
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
        }
    }
}

@MainActor
enum FullScreenController {
    static func toggle(window: NSWindow? = nil) {
        let needsPromotion = NSApp.activationPolicy() != .regular
        if needsPromotion {
            NSApp.setActivationPolicy(.regular)
        }
        NSApp.activate(ignoringOtherApps: true)

        let performToggle = {
            guard let target = window
                ?? NSApp.keyWindow
                ?? NSApp.mainWindow
                ?? NSApp.windows.first(where: { $0.canBecomeMain && !($0 is NSPanel) })
            else {
                return
            }

            target.styleMask.insert(.resizable)
            target.collectionBehavior.remove(.fullScreenNone)
            target.collectionBehavior.remove(.fullScreenAuxiliary)
            target.collectionBehavior.insert(.fullScreenPrimary)
            target.makeKeyAndOrderFront(nil)
            target.toggleFullScreen(nil)
        }

        if needsPromotion {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                performToggle()
            }
        } else {
            performToggle()
        }
    }
}
