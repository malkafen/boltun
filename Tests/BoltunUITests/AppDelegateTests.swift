import AppKit
import BoltunKit
import Foundation
import Testing
@testable import BoltunUI

private final class WakeConnector: WebSocketConnector, @unchecked Sendable {
    private let lock = NSLock()
    private var connections: [URL: Int] = [:]

    var counts: [Int] { lock.withLock { connections.values.sorted() } }

    func connect(url: URL, token: String) -> WebSocketConnection {
        lock.withLock { connections[url, default: 0] += 1 }
        return IdleConnection()
    }
}

@MainActor
struct AppDelegateTests {
    @Test func wakeReconnectsEverySignedInServer() async {
        _ = NSApplication.shared
        let servers = [Harness.server(), Harness.server("Beta", port: 8066), Harness.server("Signed out", port: 8067)]
        let connector = WakeConnector()
        let model = AppModel(
            store: MemoryAppStateStore(AppState(servers: servers)),
            credentials: MemoryCredentialStore([servers[0].id: "first", servers[1].id: "second"]),
            transport: FakeTransport()
        ) { url, token in
            RealtimeClient(url: url, token: token, connector: connector, handshakeTimeout: nil)
        }
        let delegate = AppDelegate()
        delegate.workspaceNotifications = NotificationCenter()
        delegate.environment = AppEnvironment(model: model, center: SilentNotificationCenter(), dock: FakeDock(), loginItem: FakeLoginItem())
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        defer {
            delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
            delegate.environment.mainWindow?.orderOut(nil)
        }
        #expect(await eventually(timeout: 60.0) { connector.counts == [1, 1] })
        delegate.workspaceNotifications.post(name: NSWorkspace.didWakeNotification, object: NSWorkspace.shared)
        #expect(await eventually(timeout: 60.0) { connector.counts == [2, 2] })
        #expect(model.session(for: servers[2].id)?.connection == .unauthorized)
    }

    @Test func drivesEnvironmentThroughLifecycle() async {
        _ = NSApplication.shared
        let harness = await Harness.connected()
        let delegate = AppDelegate()
        let environment = harness.environment()
        delegate.environment = environment
        let notification = Notification(name: NSApplication.didFinishLaunchingNotification)
        delegate.applicationWillFinishLaunching(notification)
        #expect(NSApp.appearance?.name == .darkAqua)
        delegate.applicationDidFinishLaunching(notification)
        #expect(environment.mainWindow?.isVisible == true)
        environment.mainWindow?.orderOut(nil)
        #expect(!delegate.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false))
        #expect(environment.mainWindow?.isVisible == true)
        #expect(!delegate.applicationShouldTerminateAfterLastWindowClosed(NSApp))

        delegate.application(NSApp, open: [URL(string: "mattermost://chat.example.com:8065/team-two/channels/random")!])
        #expect(await eventually { harness.model.selectedSession?.currentChannelId == "c4" })

        let event = NSAppleEventDescriptor(eventClass: AEEventClass(kInternetEventClass), eventID: AEEventID(kAEGetURL), targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        event.setParam(NSAppleEventDescriptor(string: "mattermost://chat.example.com:8065/team-one/channels/off-topic"), forKeyword: keyDirectObject)
        delegate.handleURLEvent(event, replyEvent: NSAppleEventDescriptor.null())
        #expect(await eventually { harness.model.selectedSession?.currentChannelId == "c2" })
        delegate.handleURLEvent(NSAppleEventDescriptor.null(), replyEvent: NSAppleEventDescriptor.null())

        delegate.applicationWillTerminate(notification)
        #expect(harness.model.selectedSession?.connection == .idle)
        environment.mainWindow?.orderOut(nil)
    }
}
