import AppKit
import Foundation
import Observation
import TensorBarCore
import UserNotifications

/// Delivers GPU Watch alerts as native macOS notifications and routes clicks
/// on them back into the dashboard.
@MainActor
@Observable
final class WatchNotifier: NSObject, UNUserNotificationCenterDelegate {
    enum Authorization: Equatable {
        case unknown, notDetermined, denied, allowed, unsupported
    }

    struct NavigationRequest: Equatable {
        let id = UUID()
        let target: GPUWatchTarget
    }

    static let shared = WatchNotifier()

    private(set) var authorization: Authorization = .unknown
    /// Set when the user clicks an alert; the dashboard consumes and clears it.
    private(set) var pendingNavigation: NavigationRequest?
    /// Opens and focuses the dashboard window. Installed by the app scene.
    @ObservationIgnored var openDashboard: (() -> Void)?

    /// `UNUserNotificationCenter` traps when the process is not an app bundle
    /// (for example under `swift run`), so every call is gated on this.
    private var isSupported: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    override init() {
        super.init()
        guard isSupported else {
            authorization = .unsupported
            return
        }
        UNUserNotificationCenter.current().delegate = self
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.refreshAuthorization()
            }
        }
        Task { await refreshAuthorization() }
    }

    func refreshAuthorization() async {
        guard isSupported else { return }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        authorization = Self.map(settings.authorizationStatus)
    }

    /// Asks for permission if it has not been decided yet. Returns whether alerts are allowed.
    @discardableResult
    func requestAuthorizationIfNeeded() async -> Bool {
        guard isSupported else { return false }
        await refreshAuthorization()
        if authorization == .notDetermined {
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            await refreshAuthorization()
        }
        return authorization == .allowed
    }

    func deliver(_ records: [GPUWatchRecord]) {
        guard isSupported, !records.isEmpty else { return }
        Task { @MainActor in
            await refreshAuthorization()
            guard authorization == .allowed else { return }
            for record in records {
                post(
                    title: record.title,
                    body: record.body,
                    identifier: record.id.uuidString,
                    userInfo: record.target.userInfo
                )
            }
        }
    }

    func sendTest() async {
        guard await requestAuthorizationIfNeeded() else { return }
        post(title: "TensorBar GPU Watch", body: "Notifications are working.", identifier: "tensorbar-test-\(UUID().uuidString)")
    }

    /// Brings the dashboard forward and asks it to show `target`.
    func navigate(to target: GPUWatchTarget) {
        pendingNavigation = NavigationRequest(target: target)
        openDashboard?()
    }

    func consumeNavigation(_ request: NavigationRequest) {
        if pendingNavigation == request { pendingNavigation = nil }
    }

    private func post(title: String, body: String, identifier: String, userInfo: [String: Any] = [:]) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.userInfo = userInfo
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    private static func map(_ status: UNAuthorizationStatus) -> Authorization {
        switch status {
        case .notDetermined: return .notDetermined
        case .denied: return .denied
        case .authorized, .provisional, .ephemeral: return .allowed
        @unknown default: return .unknown
        }
    }

    // Show banners even while TensorBar is the frontmost app.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              let target = GPUWatchTarget(userInfo: response.notification.request.content.userInfo)
        else { return }
        await MainActor.run {
            WatchNotifier.shared.navigate(to: target)
        }
    }
}
