import AppKit
import Quartz
import SwiftUI

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
    var workspaceNotifications = NSWorkspace.shared.notificationCenter
    public lazy var environment = AppEnvironment.live()

    public func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.appearance = NSAppearance(named: .darkAqua)
        NSWindow.allowsAutomaticWindowTabbing = false
        installURLHandler()
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        installURLHandler()
        environment.launch()
        workspaceNotifications.addObserver(
            self, selector: #selector(didWake(_:)), name: NSWorkspace.didWakeNotification, object: nil
        )
    }

    @objc private func didWake(_ notification: Notification) {
        for session in environment.model.sessions.values {
            session.reconnectRealtime()
        }
    }

    public func applicationDidBecomeActive(_ notification: Notification) {
        environment.appDidBecomeActive()
    }

    public func applicationDidResignActive(_ notification: Notification) {
        environment.appDidResignActive()
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        environment.showMainWindow()
        return false
    }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    public func applicationWillTerminate(_ notification: Notification) {
        workspaceNotifications.removeObserver(self, name: NSWorkspace.didWakeNotification, object: nil)
        environment.shutdown()
    }

    public func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { open(url) }
    }

    func installURLHandler() {
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleURLEvent(_:replyEvent:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL)
        )
    }

    @objc func handleURLEvent(_ event: NSAppleEventDescriptor, replyEvent: NSAppleEventDescriptor) {
        guard let value = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue, let url = URL(string: value) else { return }
        open(url)
    }

    func open(_ url: URL) {
        let environment = self.environment
        Task { await environment.handle(url: url) }
    }

    nonisolated public override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        MainActor.assumeIsolated { QuickLookPanel.shared }.url != nil
    }

    nonisolated public override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { QuickLookPanel.shared.attach(panel) }
    }

    nonisolated public override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { QuickLookPanel.shared.detach(panel) }
    }
}
