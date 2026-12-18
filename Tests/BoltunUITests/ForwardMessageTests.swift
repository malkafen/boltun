import SwiftUI
import Testing
@testable import BoltunKit
@testable import BoltunUI

@MainActor @Suite struct ForwardMessageTests {
    func routes(_ transport: RoutedTransport, _ session: ServerSession, post: Post) {
        transport.on("GET", "posts/\(post.id)", value: post)
        transport.on("GET", "channels/\(post.channelId)", value: session.channels[post.channelId])
        transport.on("POST", "posts") { request in
            let json = body(request)
            let result = Post(id: "forward", userId: "me", channelId: json["channel_id"] as? String ?? "",
                              message: json["message"] as? String ?? "")
            return (201, try! MattermostJSON.encoder.encode(result))
        }
    }

    @Test(arguments: ["p1", "p3", "p4", "p6"])
    func sendsOnlyTheLinkAndOptionalComment(id: String) async throws {
        let transport = Fixture.transport()
        let workspace = Fixture.workspace(transport: transport)
        let session = workspace.session
        let post = try #require(session.posts[id])
        routes(transport, session, post: post)
        session.timelines["offtopic"] = session.timelines["town"]
        let draft = workspace.composer(for: ComposerTarget(channelId: "town"))
        draft.replaceText("in progress")
        let model = try #require(ForwardMessage(session: session, postId: id))
        #expect(model.destinationId == nil)
        #expect(!model.restricted)
        #expect(!(await model.submit()))
        model.destinationId = "offtopic"
        model.comment = id == "p4" ? "  " : "  Please review\nThanks!  "
        let link = "http://mm.test/engineering/pl/\(id)"
        let expected = id == "p4" ? link : "Please review\nThanks!\n" + link
        #expect(await model.submit())
        #expect(!(await model.submit()))
        let posts = transport.requests("POST", "posts")
        #expect(posts.count == 1)
        let json = body(try #require(posts.first))
        #expect(json["message"] as? String == expected)
        #expect(json["channel_id"] as? String == "offtopic")
        #expect(json["root_id"] as? String == "")
        #expect(json["file_ids"] as? [String] == [])
        #expect(session.posts["forward"]?.message == expected)
        #expect(session.currentChannelId == "offtopic")
        #expect(draft.text == "in progress")
    }

    @Test(arguments: ["secret", "dm-alice", "gm"])
    func privateMessagesNeverLeaveTheirConversation(channel: String) async throws {
        let transport = Fixture.transport()
        let workspace = Fixture.workspace(transport: transport)
        let session = workspace.session
        let post = Post(id: "private", userId: "alice", channelId: channel, message: "confidential")
        session.posts[post.id] = post
        session.currentChannelId = channel
        routes(transport, session, post: post)
        let model = try #require(ForwardMessage(session: session, postId: post.id))
        #expect(model.restricted)
        #expect(model.destinationId == channel)
        #expect(model.destinations(in: workspace).map(\.id) == [channel])
        model.destinationId = "town"
        #expect(!(await model.submit()))
        await #expect(throws: (any Error).self) {
            try await session.forwardPost(postId: post.id, to: "town", comment: "")
        }
        #expect(transport.requests.isEmpty)
        model.destinationId = channel
        #expect(await model.submit())
        #expect(session.posts["forward"]?.channelId == channel)
        #expect(session.posts["forward"]?.message == "http://mm.test/engineering/pl/private")
    }

    @Test func filtersDestinationsAndRejectsExpiredPostsAndCommands() async throws {
        let transport = Fixture.transport()
        let workspace = Fixture.workspace(transport: transport)
        let session = workspace.session
        session.members["muted"] = nil
        let model = try #require(ForwardMessage(session: session, postId: "p1"))
        #expect(Set(model.destinations(in: workspace).map(\.id)) == ["town", "offtopic", "secret", "dm-alice", "dm-bob", "gm"])
        model.query = "alice"
        #expect(model.destinations(in: workspace).contains { $0.id == "dm-alice" })
        model.destinationId = "town"
        for text in ["/logout", "  \n /echo hello", "//test", String(repeating: "🙂", count: session.config.maxPostSize)] {
            model.comment = text
            #expect(model.validation != nil)
            #expect(!(await model.submit()))
        }
        let post = try #require(session.posts["p1"])
        for type in [PostType.burnOnRead, "system_ephemeral", "custom_event"] {
            session.posts["p1"]?.type = type
            #expect(model.source == nil)
        }
        session.posts["p1"] = post
        session.pendingPostIds.insert(post.id)
        for id in ["p0", "p1", "p7", "unknown"] {
            #expect(ForwardMessage(session: session, postId: id) == nil)
        }
        session.deletedPostIds.insert("p1")
        #expect(ForwardMessage(session: session, postId: "p3") == nil)
        #expect(transport.requests.isEmpty)
    }

    @Test func rechecksSourceAndKeepsCommentAfterServerErrors() async throws {
        let transport = Fixture.transport()
        let session = Fixture.session(transport: transport)
        let post = try #require(session.posts["p1"])
        let model = try #require(ForwardMessage(session: session, postId: post.id))
        model.destinationId = "dm-alice"
        model.comment = "take a look"
        #expect(!(await model.submit()))
        #expect(model.error != nil)
        routes(transport, session, post: post)
        var source = try #require(session.channels["town"])
        source.type = .private
        transport.on("GET", "channels/town", value: source)
        #expect(!(await model.submit()))
        transport.on("GET", "channels/town", json: #"{"id":"town","team_id":"t1","delete_at":0}"#)
        #expect(!(await model.submit()))
        var burned = post
        burned.type = PostType.burnOnRead
        routes(transport, session, post: burned)
        #expect(!(await model.submit()))
        #expect(transport.requests("POST", "posts").isEmpty)
        routes(transport, session, post: post)
        transport.on("POST", "posts", status: 403, json: #"{"message":"Forbidden"}"#)
        #expect(!(await model.submit()))
        #expect(model.error == "Forbidden")
        #expect(!model.sending)
        #expect(model.comment == "take a look")
        #expect(session.currentChannelId == "town")
    }

    @Test(arguments: ["logout", "removed", "deleted", "team", "archived"])
    func cannotForwardAfterLosingAccess(reason: String) async throws {
        let transport = Fixture.transport()
        let gate = GatedTransport(transport, method: "GET", path: "channels/town")
        let session = ServerSession(serverId: UUID(), client: APIClient(baseURL: Fixture.serverURL, token: "token", transport: gate))
        Fixture.populate(session)
        routes(transport, session, post: try #require(session.posts["p1"]))
        let model = try #require(ForwardMessage(session: session, postId: "p1"))
        model.destinationId = "offtopic"
        let task = Task { await model.submit() }
        #expect(await eventually { gate.waitingCount == 1 })
        #expect(!(await model.submit()))
        switch reason {
        case "logout": session.updateToken(nil)
        case "removed": session.members["town"] = nil
        case "deleted": session.posts["p1"] = nil
        case "team": session.currentTeamId = "t2"
        default: session.channels["offtopic"]?.deleteAt = 1
        }
        gate.releaseOne()
        #expect(!(await task.value))
        #expect(transport.requests("POST", "posts").isEmpty)
    }

    @Test(arguments: [true, false])
    func ignoresLateRepliesAfterLogoutOrNavigation(logout: Bool) async throws {
        let transport = Fixture.transport()
        let gate = GatedTransport(transport, method: "POST", path: "posts")
        let session = ServerSession(serverId: UUID(), client: APIClient(baseURL: Fixture.serverURL, token: "token", transport: gate))
        Fixture.populate(session)
        routes(transport, session, post: try #require(session.posts["p4"]))
        let message = try #require(ForwardMessage(session: session, postId: "p4"))
        message.destinationId = "offtopic"
        let task = Task { await message.submit() }
        #expect(await eventually { gate.waitingCount == 1 })
        if logout {
            session.updateToken(nil)
        } else {
            session.currentChannelId = "secret"
        }
        gate.releaseOne()
        let sent = await task.value
        #expect(sent == !logout)
        #expect((session.posts["forward"] == nil) == logout)
        #expect(session.currentChannelId == (logout ? "town" : "secret"))
    }

    @Test func rendersSelector() async throws {
        let workspace = Fixture.workspace()
        let message = try #require(ForwardMessage(session: workspace.session, postId: "p1"))
        let view = ForwardMessageSheet(workspace: workspace, message: message)
        let image = await MainSnapshot.render(view, size: CGSize(width: 480, height: 510))
        #expect(MainSnapshot.distinctColors(image) > 3)
    }
}
