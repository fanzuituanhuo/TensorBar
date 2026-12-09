import AppKit
import SwiftUI
import TensorBarCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Start unobtrusively in the menu bar; promote to regular activation policy when a window opens.
        NSApp.setActivationPolicy(.accessory)

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleWindowWillClose),
            name: NSWindow.willCloseNotification,
            object: nil
        )
    }

    @objc private func handleWindowWillClose(_ notification: Notification) {
        DispatchQueue.main.async {
            let hasVisibleMainWindow = NSApp.windows.contains { window in
                window.isVisible && window.canBecomeMain && !(window is NSPanel)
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

    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow
    @State private var store: GPUStore

    init() {
        let gpuStore = GPUStore()
        gpuStore.startPolling()
        _store = State(initialValue: gpuStore)
    }

    var body: some Scene {
        // Primary AI Computing Workspace Window
        Window("TensorBar", id: Self.dashboardWindowID) {
            WorkspaceView(store: store)
                .frame(minWidth: 920, minHeight: 600)
        }
        .defaultSize(width: 1120, height: 700)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(after: .newItem) {
                Button("Refresh All GPUs") {
                    Task { await store.refreshAll() }
                }
                .keyboardShortcut("r", modifiers: .command)
            }
        }

        // Compact macOS Menu Bar Companion
        MenuBarExtra {
            MenuBarPopoverView(store: store) {
                openDashboardWindow()
            }
        } label: {
            MenuBarLabelView(store: store)
        }
        .menuBarExtraStyle(.window)

        // Native macOS Settings Scene (⌘,)
        Settings {
            SettingsView(store: store, compact: true)
                .frame(width: 560, height: 480)
        }
    }

    private func openDashboardWindow() {
        NSApp.setActivationPolicy(.regular)
        openWindow(id: Self.dashboardWindowID)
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
