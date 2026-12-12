import AppKit
import SwiftUI
import TensorBarCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    var openDashboard: (() -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard !hasVisibleWindows, let openDashboard else { return true }
        openDashboard()
        return false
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
    @State private var projects: ProjectStore
    @State private var didCheckStartupPresentation = false

    init() {
        let isDemo = CommandLine.arguments.contains("--demo")
            || ProcessInfo.processInfo.environment["TENSORBAR_DEMO"] == "1"
        let gpuStore = isDemo ? GPUStore.makeDemo() : GPUStore()
        let projectStore = isDemo ? ProjectStore.makeDemo() : ProjectStore()
        // GPUStore already loaded saved hosts. ProjectStore starts empty, and SwiftUI
        // onChange does not run until the dashboard view exists.
        projectStore.reconcile(servers: gpuStore.servers)
        _projects = State(initialValue: projectStore)
        if !isDemo {
            // Created eagerly so a click on a notification that launched the app is not missed.
            let notifier = WatchNotifier.shared
            gpuStore.onWatchAlerts = { records in notifier.deliver(records) }
        }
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
            WorkspaceView(store: store, projects: projects)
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
                    appDelegate.openDashboard = { [openWindow] in
                        openWindow(id: Self.dashboardWindowID)
                    }
                    let notifier = WatchNotifier.shared
                    notifier.openDashboard = { [openWindow] in
                        openWindow(id: Self.dashboardWindowID)
                        NSApp.activate(ignoringOtherApps: true)
                    }
                    if notifier.pendingNavigation != nil {
                        notifier.openDashboard?()
                    }
                    guard !didCheckStartupPresentation else { return }
                    didCheckStartupPresentation = true
                    if store.showWelcomeOnLaunch, notifier.pendingNavigation == nil {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                            openCenteredWindow(id: Self.welcomeWindowID)
                        }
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
