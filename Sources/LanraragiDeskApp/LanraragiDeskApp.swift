import SwiftUI
import AppKit

@main
struct LanraragiDeskApp: App {
    @StateObject private var appModel = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(appModel)
                .onChange(of: scenePhase) { _, newPhase in
                    guard newPhase != .active else { return }
                    Task {
                        await appModel.activity.flush()
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    appModel.activity.flushForTermination()
                }
        }
        .windowStyle(.automatic)
        .windowToolbarStyle(.unifiedCompact(showsTitle: false))
        .commands {
            ReaderZoomCommands()
            ReaderOpenInLANraragiCommands(appModel: appModel)
        }

        Settings {
            SettingsView()
                .environmentObject(appModel)
                .padding()
                .frame(width: 740, height: 600)
        }

        Window("Reader", id: "reader") {
            if let route = appModel.activeReaderRoute {
                ReaderView(route: route)
                    .environmentObject(appModel)
                    .frame(minWidth: 960, minHeight: 640)
            } else {
                ContentUnavailableView("No Archive Selected", systemImage: "book.closed")
                    .frame(minWidth: 520, minHeight: 360)
            }
        }
        .windowToolbarStyle(.unifiedCompact(showsTitle: false))
    }
}

private struct ReaderOpenInLANraragiCommands: Commands {
    @ObservedObject var appModel: AppModel

    var body: some Commands {
        CommandGroup(after: .toolbar) {
            Button("Open in LANraragi") {
                guard let route = appModel.activeReaderRoute else { return }
                appModel.openInLANraragi(route: route)
            }
            .keyboardShortcut("o", modifiers: [.command, .shift])
            .disabled(appModel.activeReaderRoute == nil)
        }
    }
}

private struct ReaderZoomCommands: Commands {
    var body: some Commands {
        CommandGroup(after: .toolbar) {
            ReaderZoomMenu()
        }
    }
}
