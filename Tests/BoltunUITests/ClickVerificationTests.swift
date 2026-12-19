import AppKit
import SwiftUI
import Testing
@testable import BoltunKit
@testable import BoltunUI

@Suite(.serialized, .enabled(if: InteractiveSession.available))
@MainActor
struct ClickVerificationTests {
    private func present<V: View>(_ view: V, width: CGFloat, height: CGFloat) async throws -> NSWindow {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: height), styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view.frame(width: width, height: height).background(Theme.content).preferredColorScheme(.dark))
        window.center()
        window.orderFrontRegardless()
        do {
            try await settle()
        } catch {
            window.close()
            throw error
        }
        return window
    }

    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(450))
    }

    private func click(_ window: NSWindow, x: CGFloat, y: CGFloat) async throws {
        let point = NSPoint(x: x, y: window.frame.height - y)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            window.sendEvent(event)
        }
        try await settle()
    }

    @Test func conversationSwitchClearsProfileAndRetargetsAvatar() async throws {
        let workspace = Fixture.workspace()
        workspace.session.currentChannelId = "dm-alice"
        let window = try await present(ChannelView(workspace: workspace), width: 760, height: 500)
        defer { window.close() }
        try await click(window, x: 30, y: 28)
        #expect(workspace.profilePopover?.request.userId == "alice")
        workspace.session.currentChannelId = "dm-bob"
        try await settle()
        #expect(workspace.profilePopover == nil)
        try await click(window, x: 30, y: 28)
        #expect(workspace.profilePopover?.request.userId == "bob")
        workspace.hideProfile()
    }

    @Test func sidebarAvatarDoesNotSelectTheConversation() async throws {
        let workspace = Fixture.workspace()
        let row = try #require(SidebarRowModel.make(channelId: "dm-bob", session: workspace.session))
        var selections = 0
        let view = SidebarRow(row: row, workspace: workspace) { selections += 1 }
        let window = try await present(view, width: 250, height: 50)
        defer { window.close() }
        try await click(window, x: 26, y: 25)
        #expect(workspace.profilePopover?.request.userId == "bob")
        #expect(selections == 0)
        workspace.hideProfile()
        try await settle()
        try await click(window, x: 68, y: 25)
        #expect(workspace.profilePopover == nil)
        #expect(selections == 1)
    }

    @Test func pinnedAvatarDoesNotJump() async throws {
        let transport = Fixture.transport()
        let workspace = Fixture.workspace(transport: transport)
        let post = try #require(workspace.session.posts["p8"])
        transport.on("GET", "channels/town/pinned", value: PostList(order: [post.id], posts: [post.id: post]))
        let window = try await present(PinnedPostsButton(workspace: workspace, channelId: "town"), width: 740, height: 80)
        defer { window.close() }
        try await click(window, x: 370, y: 40)
        let child = window.childWindows?.first(where: \.isVisible)
        let overlay = try #require(child)
        let insetX = (overlay.frame.width - 380) / 2
        let insetY = (overlay.frame.height - 360) / 2
        try await click(overlay, x: insetX + 30, y: insetY + 110)
        #expect(workspace.profilePopover?.request.userId == "carol")
        #expect(workspace.highlightedPostId == nil)
        #expect(overlay.isVisible)
        #expect(await eventually(timeout: 2.0) {
            overlay.childWindows?.contains(where: \.isVisible) == true
        })
        workspace.hideProfile()
    }

    @Test func reactionListOpensProfileWithoutJumping() async throws {
        let workspace = Fixture.workspace()
        let person = ReactionPerson(id: "bob", name: "Bob", isMe: false)
        let reaction = ReactionChipModel(emojiName: "tada", glyph: "🎉", count: 1, isMine: false, people: [person])
        let post = try #require(workspace.session.posts["p2"])
        let context = workspace.timelineContext(lastViewedAt: 0, showReplyContext: true)
        let model = TimelineBuilder.row(for: post, previous: nil, continuation: false, context: context)
        let row = MessageRow(model: model, workspace: workspace)
        let view = AllReactionsView(reactions: [reaction], client: nil, onSelect: row.showReactorProfile)
        let window = try await present(view, width: 350, height: 90)
        defer { window.close() }
        try await click(window, x: 88, y: 64)
        #expect(workspace.profilePopover?.request.userId == "bob")
        #expect(workspace.profilePopover?.anchor == row.reactionProfileAnchor)
        #expect(workspace.highlightedPostId == nil)
    }
}
