import SwiftUI

@main struct MyApp: App {
    @State private var workspace: Workspace?
    @State private var startupError: String?
    @State private var deviceCheckStarted = false
    var body: some Scene {
        WindowGroup {
            Group {
                if let workspace { ContentView(workspace: workspace) }
                else if let startupError { ContentUnavailableView("Storage unavailable", systemImage: "externaldrive.badge.exclamationmark", description: Text(startupError)) }
                else { ProgressView("Opening CHOPSHOP").task { do { let loaded = try Workspace(); await loaded.restoreMostRecent(); workspace = loaded } catch { startupError = error.localizedDescription } } }
            }.preferredColorScheme(.dark)
                .task(id: workspace != nil) {
                    #if DEBUG && targetEnvironment(simulator)
                    if ProcessInfo.processInfo.arguments.contains("--ui-fixture"), let workspace, workspace.project.source == nil {
                        await workspace.installUIFixture()
                    }
                    #endif
                }
                .task {
                    #if DEBUG
                    if ProcessInfo.processInfo.arguments.contains("--verify-stems"), !deviceCheckStarted {
                        deviceCheckStarted = true
                        await StemDeviceCheck().run()
                    }
                    if ProcessInfo.processInfo.arguments.contains("--verify-stems-long"), !deviceCheckStarted {
                        deviceCheckStarted = true
                        UIApplication.shared.isIdleTimerDisabled = true
                        await StemDeviceCheck().runLong()
                        UIApplication.shared.isIdleTimerDisabled = false
                    }
                    #endif
                }
        }
    }
}
