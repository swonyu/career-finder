import SwiftUI

@main
struct CareerFinderApp: App {
    #if os(iOS)
    @UIApplicationDelegateAdaptor(CareerNotificationAppDelegate.self) private var notificationDelegate
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var nativeStore = CareerAppEnvironment.career

    init() { CareerSearchAlerts.registerBackgroundRefresh() }
    #endif
    var body: some Scene {
        WindowGroup("Career Finder") {
            #if os(iOS)
            NativeCareerRoot().environmentObject(nativeStore)
                #if DEBUG
                .environment(\.openURL, OpenURLAction { url in
                    if CareerAppEnvironment.isUIAcceptance && ProcessInfo.processInfo.environment["CAREER_UI_INTERCEPT_EXTERNAL_POSTING"] == "1" {
                        CareerAppEnvironment.recordAcceptedExternalURL(url)
                        return .handled
                    }
                    return .systemAction
                })
                #endif
                .task(id: scenePhase == .active) {
                    guard scenePhase == .active else { return }
                    await Task.yield()
                    await CareerSearchAlerts.shared.refreshPermission()
                    #if DEBUG
                    if CareerAppEnvironment.isUIAcceptance && ProcessInfo.processInfo.environment["CAREER_UI_SEARCH_ALERT_PARALLEL_CHECKS"] == "1" {
                        async let first = CareerSearchAlerts.shared.checkIfDue()
                        async let second = CareerSearchAlerts.shared.checkIfDue()
                        _ = await (first, second)
                        return
                    }
                    #endif
                    await CareerSearchAlerts.shared.checkIfDue()
                }
            #endif
        }
    }
}
