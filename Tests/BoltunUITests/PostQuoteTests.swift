import AppKit
import SwiftUI
import Testing
@testable import BoltunKit
@testable import BoltunUI

@Suite(.serialized) @MainActor struct PostQuoteTests {
    @Test func preservesMarkdownIndentationAndBlankLines() {
        let code = "  \r\n```swift\r  let a = 1 \t\r\n \n\n```\n> nested  \r\n  "
        let expected = "> ```swift\n>   let a = 1\n>\n>\n> ```\n> > nested\n\n"
        #expect(PostQuote.appending(code, to: "\t  ") == expected)
        #expect(PostQuote.appending(code, to: " draft \n ") == " draft\n\n" + expected)
        #expect(PostQuote.appending(" \t\r\n", to: " draft \n ") == " draft \n ")
    }

    @Test func quotesIntoThePaneWhereTheMenuWasOpened() throws {
        let transport = Fixture.transport()
        let workspace = Fixture.workspace(transport: transport)
        let root = try #require(workspace.session.posts["p1"])
        let reply = try #require(workspace.session.posts["p3"])
        workspace.rightPane = .thread(root.id)
        let channel = workspace.composer(for: ComposerTarget(channelId: "town"))
        let thread = workspace.composer(for: ComposerTarget(channelId: "town", rootId: root.id))
        let upload = PendingUpload(filename: "file.txt", size: 4, state: .uploading)
        channel.uploads = [upload]
        channel.replaceText("🎉 draft  ", cursor: 0)
        thread.replaceText("thread draft")
        channel.showPreview(context: workspace.markupContext())
        #expect(channel.isPreviewing)
        workspace.quote(reply, inThread: false)
        #expect(!channel.isPreviewing)
        #expect(channel.text == "🎉 draft\n\n> \(reply.message)\n\n")
        #expect(channel.cursor == channel.text.utf16.count)
        #expect(channel.uploads == [upload])
        #expect(channel.focusRevision == 1)
        #expect(thread.focusRevision == 0)
        #expect(thread.text == "thread draft")
        workspace.quote(root, inThread: true)
        workspace.quote(reply, inThread: true)
        #expect(thread.text == "thread draft\n\n> \(root.message)\n\n> \(reply.message)\n\n")
        #expect(thread.focusRevision == 2)
        #expect(channel.focusRevision == 1)
        #expect(workspace.threadRootId == root.id)
        #expect(transport.requests.isEmpty)
    }

    @Test func skipsDeletedPendingSystemAndBurnOnReadPosts() throws {
        let workspace = Fixture.workspace()
        let session = workspace.session
        var burn = Post(id: "b", userId: "alice", channelId: "town", message: "secret", type: PostType.burnOnRead)
        var pending = try #require(session.posts["p1"])
        pending.pendingPostId = pending.id
        let files = Post(id: "f", userId: "me", channelId: "town", message: " \n ", fileIds: ["file"])
        let system = try #require(session.posts["p0"])
        var deleted = try #require(session.posts["p7"])
        deleted.message = "removed"
        for post in [burn, pending, files, system, deleted] {
            session.posts[post.id] = post
            #expect(!workspace.canQuote(post, inThread: false))
            workspace.quote(post, inThread: false)
        }
        burn.metadata.expireAt = Fixture.minutes(90)
        session.posts[burn.id] = burn
        #expect(burn.isBurnOnReadRevealed(by: session.myId))
        workspace.quote(burn, inThread: false)
        #expect(workspace.composerCount == 0)
    }

    @Test func revalidatesTheSourceAndDestinationOnClick() throws {
        let workspace = Fixture.workspace()
        let session = workspace.session
        let post = try #require(session.posts["p1"])
        let reply = try #require(session.posts["p3"])
        session.posts[post.id]?.message = "new version"
        workspace.quote(post, inThread: false)
        session.posts[post.id] = post
        session.posts[post.id]?.type = PostType.burnOnRead
        workspace.quote(post, inThread: false)
        session.posts[post.id] = nil
        workspace.quote(post, inThread: false)
        workspace.rightPane = .thread(post.id)
        workspace.quote(reply, inThread: true)
        session.posts[post.id] = post
        session.posts[post.id]?.deleteAt = 1
        workspace.quote(reply, inThread: true)
        session.posts[post.id] = post
        workspace.rightPane = .thread("p2")
        workspace.quote(reply, inThread: true)
        session.currentChannelId = "offtopic"
        workspace.quote(post, inThread: false)
        session.currentChannelId = "town"
        session.channels["town"]?.deleteAt = 1
        workspace.quote(post, inThread: false)
        session.channels["town"]?.deleteAt = 0
        session.members["town"]?.userId = "alice"
        workspace.quote(post, inThread: false)
        session.members["town"] = nil
        workspace.quote(post, inThread: false)
        let dm = Post(id: "dm", userId: "alice", channelId: "dm-alice", message: "hello")
        session.currentChannelId = dm.channelId
        session.posts[dm.id] = dm
        #expect(workspace.canQuote(dm, inThread: false))
        session.users["alice"]?.deleteAt = 1
        workspace.quote(dm, inThread: false)
        #expect(workspace.composerCount == 0)
    }

    @Test func keepsEditsAndSlashCommandsSeparate() throws {
        let workspace = Fixture.workspace()
        let session = workspace.session
        let state = workspace.composer(for: ComposerTarget(channelId: "town"))
        let post = Post(id: "cmd", userId: "alice", channelId: "town", message: "/leave\n/other")
        session.posts[post.id] = post
        let mine = try #require(session.posts["p4"])
        state.replaceText("  /echo ")
        state.beginEditing(mine)
        workspace.quote(post, inThread: false)
        #expect(state.text == mine.message)
        #expect(workspace.localError != nil)
        state.cancelEdit()
        workspace.dismissError()
        workspace.quote(post, inThread: false)
        #expect(state.text == "  /echo ")
        #expect(workspace.localError != nil)
        state.replaceText("")
        workspace.quote(post, inThread: false)
        #expect(state.text == "> /leave\n> /other\n\n")
        state.replaceText("//echo")
        workspace.quote(post, inThread: false)
        #expect(state.text == "//echo\n\n> /leave\n> /other\n\n")
    }

    @Test func sendsQuotedCommandAsAnOrdinaryThreadReply() async throws {
        let transport = Fixture.transport()
        let workspace = Fixture.workspace(transport: transport)
        let post = Post(id: "cmd", userId: "alice", channelId: "town", rootId: "p1", message: "/leave")
        let reply = Post(id: "new", userId: "me", channelId: "town", rootId: "p1", message: "> /leave\n\nSee above.")
        transport.on("POST", "posts", status: 201, value: reply)
        workspace.session.posts[post.id] = post
        workspace.rightPane = .thread("p1")
        workspace.quote(post, inThread: true)
        let state = workspace.composer(for: ComposerTarget(channelId: "town", rootId: "p1"))
        state.replaceText(state.text + "See above.")
        await state.send()
        let request = try #require(transport.requests("POST", "posts").first)
        #expect(body(request)["message"] as? String == reply.message)
        #expect(body(request)["root_id"] as? String == "p1")
        #expect(body(request)["channel_id"] as? String == "town")
        #expect(transport.requests("POST", "commands/execute").isEmpty)
        #expect(state.text.isEmpty)
    }

    @Test(arguments: [false, true])
    func focusesComposerAndScrollsToReply(fromPreview: Bool) async throws {
        let workspace = Fixture.workspace()
        let state = workspace.composer(for: ComposerTarget(channelId: "town"))
        let post = Post(id: "long", userId: "alice", channelId: "town", message: String(repeating: "🎉\n", count: 60))
        workspace.session.posts[post.id] = post
        let hosting = NSHostingView(rootView: ComposerTextView(state: state).frame(width: 500, height: 100))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 500, height: 100), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        defer {
            window.contentView = nil
            window.close()
        }
        hosting.layoutSubtreeIfNeeded()
        MainSnapshot.pump(0.1)
        let editor = try #require(findSubview(ComposerNSTextView.self, in: hosting))
        window.makeFirstResponder(nil)
        if fromPreview {
            state.replaceText("Existing draft")
            state.showPreview(context: workspace.markupContext())
            #expect(await eventually { !editor.isEditable })
        }
        workspace.quote(post, inThread: false)
        for _ in 0..<10 {
            MainSnapshot.pump(0.02)
            try await Task.sleep(for: .milliseconds(5))
            hosting.layoutSubtreeIfNeeded()
        }
        #expect(editor.isEditable)
        #expect(window.firstResponder === editor)
        #expect(editor.string == state.text)
        #expect(editor.selectedRange() == NSRange(location: state.text.utf16.count, length: 0))
        #expect(editor.visibleRect.minY > 0)
    }
}
