import AppKit
import SwiftUI
import TensorBarCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleWindowWillClose),
            name: NSWindow.willCloseNotification,
            object: nil
        )
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    @objc private func handleWindowWillClose(_ notification: Notification) {
        DispatchQueue.main.async {
            let hasVisibleMainWindow = NSApp.windows.contains { window in
                (window.isVisible || window.styleMask.contains(.fullScreen))
                    && window.canBecomeMain
                    && !(window is NSPanel)
            }
            if !hasVisibleMainWindow {
                NSApp.setActivationPolicy(.accessory)
            }
        }
    }
}

@main
struct TensorBarApp: App {
    static let dashboardWindowID = "dashboard"
    static let welcomeWindowID = "welcome"

    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var store: GPUStore
    @State private var didCheckStartupPresentation = false

    init() {
        let gpuStore = GPUStore()
        gpuStore.startPolling()
        _store = State(initialValue: gpuStore)
    }

    var body: some Scene {
        // Launch Welcome Window (TensorBar Setup)
        Window("TensorBar Setup", id: Self.welcomeWindowID) {
            WelcomeView(store: store) {
                dismissWindow(id: Self.welcomeWindowID)
                openDashboardWindow()
            }
            .windowFullScreenBehavior(.disabled)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .defaultPosition(.center)

        // Primary AI Computing Workspace Window
        Window("TensorBar", id: Self.dashboardWindowID) {
            WorkspaceView(store: store)
                .frame(minWidth: 920, minHeight: 600)
                .windowFullScreenBehavior(.enabled)
        }
        .defaultSize(width: 1120, height: 700)
        .windowToolbarStyle(.unified)
        .windowResizability(.contentMinSize)
        .windowManagerRole(.principal)
        .commands {
            CommandGroup(after: .newItem) {
                Button("Refresh All GPUs") {
                    Task { await store.refreshAll() }
                }
                .keyboardShortcut("r", modifiers: .command)

                Divider()

                Button("Show Welcome Screen") {
                    openCenteredWindow(id: Self.welcomeWindowID)
                }
            }
        }

        // Compact macOS Menu Bar Companion
        MenuBarExtra {
            MenuBarPopoverView(store: store) {
                openDashboardWindow()
            }
        } label: {
            MenuBarLabelView(store: store)
                .onAppear {
                    guard !didCheckStartupPresentation else { return }
                    didCheckStartupPresentation = true
                    if store.showWelcomeOnLaunch {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                            openCenteredWindow(id: Self.welcomeWindowID)
                        }
                    } else {
                        NSApp.setActivationPolicy(.accessory)
                    }
                }
        }
        .menuBarExtraStyle(.window)

        // Native macOS Settings Scene (⌘,)
        Settings {
            SettingsView(store: store, compact: true)
                .frame(width: 560, height: 520)
        }
    }

    private func openDashboardWindow() {
        openCenteredWindow(id: Self.dashboardWindowID)
    }

    private func openCenteredWindow(id: String) {
        NSApp.setActivationPolicy(.regular)
        openWindow(id: id)
        NSApp.activate(ignoringOtherApps: true)
    }
}

private struct MenuBarLabelView: View {
    let store: GPUStore

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: iconName)
                .imageScale(.medium)
            Text(store.menuBarText)
                .font(.system(.caption, design: .monospaced).weight(.semibold))
        }
    }

    private var iconName: String {
        if store.enabledSnapshots.isEmpty {
            return "cpu"
        }
        if store.hasAnyError && !store.hasAnyConnectedServer {
            return "exclamationmark.triangle"
        }
        return "cpu"
    }
}
