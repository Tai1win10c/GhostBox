import SwiftUI

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    let monitor = Monitor()
    func applicationDidFinishLaunching(_ notification: Notification) { monitor.start() }
}

@main struct VPSMonitorApp: App {
    static let mark: NSImage = {
        let image = Bundle.main.url(forResource: "Mark", withExtension: "png")
            .flatMap { NSImage(contentsOf: $0) }
            ?? NSImage(systemSymbolName: "server.rack", accessibilityDescription: nil)!
        image.size = NSSize(width: 18, height: 18)
        image.isTemplate = false
        return image
    }()

    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra {
            ContentView(monitor: delegate.monitor)
        } label: {
            Image(nsImage: Self.mark)
                .renderingMode(.original)
                .accessibilityLabel(delegate.monitor.profile.title)
        }
        .menuBarExtraStyle(.window)
    }
}
