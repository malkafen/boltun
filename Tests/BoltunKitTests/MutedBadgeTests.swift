import Foundation
import Testing
@testable import BoltunKit

@MainActor
@Suite struct MutedBadgeTests {
    @Test func failedPreloadKeepsOnlyTheSafeUnreadDotWithoutRetrying() async {
        let server = MockServer()
        server.transport.on("GET", "users/me/teams/t2/channels", .error(500))
        let session = await server.startedSession(preloadsTeams: true)
        #expect(await eventually { server.transport.count("GET", "users/me/teams/t2/channels") == 1 })
        try? await Task.sleep(for: .milliseconds(50))
        #expect(server.transport.count("GET", "users/me/teams/t2/channels") == 1)
        #expect(session.teamUnread(teamId: "t2") == ChannelUnread(unread: true))
        #expect(session.lastError == nil)
        session.stop()
    }

    @Test func pendingPreloadDoesNotLeakMutedMentionsIntoDock() async throws {
        let harness = AppHarness()
        let app = harness.model()
        let session = app.makeSession(for: harness.first)
        defer { session.stop() }
        let gate = Gate()
        let server = harness.server
        let path = "users/me/teams/t2/channels/members"
        server.hold("GET", path, gate: gate) { _ in
            .object([Fixtures.member("c-beta", user: "me1", mentions: 2, markUnread: "mention")])
        }
        server.transport.on("GET", "users/me/teams/unread", object: [
            ["team_id": "t2", "msg_count": 0, "mention_count": 2, "msg_count_root": 0, "mention_count_root": 2],
        ])
        await session.start()
        await session.selectTeam("t1")
        session.markLocallyViewed("c-dev")
        #expect(await eventually { server.transport.count("GET", path) == 1 })
        #expect(server.transport.last("GET", "users/me/teams/unread")?.query["include_collapsed_threads"] == "true")
        #expect(app.badgeLabel == nil)
        await gate.open()
        try #require(await eventually { session.loadedTeams.contains("t2") })
        #expect(session.unread(channelId: "c-beta").mentions == 2)
        #expect(app.badgeLabel == nil)
        #expect(server.transport.count("GET", "channels/c-beta/posts") == 0)
    }

    @Test func newTeamsArePreloaded() async {
        let server = MockServer()
        server.transport.on("GET", "users/me/teams", object: [Fixtures.team("t1", "alpha", display: "Alpha")])
        let session = await server.startedSession(preloadsTeams: true)
        #expect(server.transport.count("GET", "users/me/teams/t2/channels") == 0)
        server.transport.on("GET", "users/me/teams", object: [Fixtures.team("t1", "alpha", display: "Alpha"), Fixtures.team("t2", "beta", display: "beta")])
        session.apply(Fixtures.wsEvent("added_to_team", data: ["team_id": "t2", "user_id": "me1"], user: "me1"))
        #expect(await eventually { server.transport.count("GET", "users/me/teams/t2/channels") == 1 })
        #expect(await eventually { session.members["c-beta"] != nil })
        session.stop()
    }

    @Test(arguments: ["c-dev", "c-dm", "c-gm"])
    func mutingKeepsBadgesLocalAndUnmutingRestoresTotals(id: String) async throws {
        let harness = AppHarness()
        let app = harness.model()
        let session = app.makeSession(for: harness.first)
        await session.start()
        defer { session.stop() }
        await session.selectTeam("t1", channelId: "c-town")
        try #require(await eventually { session.loadedTeams.contains("t2") })
        session.markLocallyViewed("c-beta")
        session.markLocallyViewed("c-dev")
        session.isAppActive = { false }
        let box = NotificationBox()
        session.onNotification = { box.items.append($0) }
        let type = try #require(session.channels[id]?.type)
        let path = "channels/\(id)/members/me1/notify_props"
        harness.server.transport.on("PUT", path, .ok)
        #expect(app.badgeLabel == nil)
        #expect(await session.setMuted(channelId: id, true))
        let post = Fixtures.post("p", channel: id, user: "u2", message: type == .open ? "@alice" : "hi", createAt: 1000)
        let event = Fixtures.posted(post, channelType: type.rawValue, mentions: ["me1"])
        session.apply(event)
        session.apply(event)
        #expect(session.unread(channelId: id) == ChannelUnread(unread: true, mentions: 1))
        #expect(session.teamUnread(teamId: "t1") == .none)
        #expect(session.directUnread == .none)
        #expect(app.badgeLabel == nil)
        #expect(box.items.isEmpty)
        #expect(await session.setMuted(channelId: id, false))
        #expect(app.badgeLabel == "1")
        #expect(box.items.isEmpty)
        let second = Fixtures.post("p2-new", channel: id, user: "u2", message: "@alice", createAt: 1100)
        session.apply(Fixtures.posted(second, channelType: type.rawValue, mentions: ["me1"]))
        #expect(app.badgeLabel == "2")
        #expect(box.items.map(\.postId) == ["p2-new"])
        #expect(await session.setMuted(channelId: id, true))
        #expect(app.badgeLabel == nil)
        session.apply(Fixtures.wsEvent("channel_viewed", data: ["channel_id": id], user: "me1"))
        #expect(session.unread(channelId: id) == .none)
        #expect(await session.setMuted(channelId: id, false))
        #expect(app.badgeLabel == nil)
        #expect(harness.server.transport.count("GET", "channels/\(id)/posts") == 0)
    }

    @Test func mutedBackgroundTeamStaysSilentAcrossLoadingAndRemoteMuteChanges() async {
        let server = MockServer()
        let session = await server.startedSession()
        defer { session.stop() }
        session.setMuted(teamId: "t2", true)
        #expect(session.teamUnread(teamId: "t2") == .none)
        #expect(!session.isQuiet(channelId: "c-dm"))
        await session.selectTeam("t2", channelId: "c-dm")
        #expect(session.isQuiet(channelId: "c-beta"))
        #expect(session.teamUnread(teamId: "t2") == .none)
        #expect(session.unread(channelId: "c-beta").mentions == 2)
        session.setMuted(teamId: "t2", false)
        #expect(session.teamUnread(teamId: "t2").mentions == 2)
        let member = Fixtures.member("c-beta", user: "me1", mentions: 2, markUnread: "mention")
        session.apply(Fixtures.wsEvent("channel_member_updated", data: ["channelMember": Fixtures.json(member)], channel: "c-beta"))
        #expect(session.teamUnread(teamId: "t2") == .none)
        session.apply(Fixtures.wsEvent("post_unread", data: ["mention_count": 3, "mention_count_root": 1], channel: "c-beta"))
        #expect(session.unread(channelId: "c-beta").mentions == 3)
        session.collapsedThreads = true
        #expect(session.unread(channelId: "c-beta").mentions == 1)
        #expect(session.teamUnread(teamId: "t2") == .none)
        #expect(server.transport.count("GET", "channels/c-beta/posts") == 0)
    }

    @Test func ignoredBroadcastsDoNotBecomeBadgesOrReappearAfterUnmute() async {
        let server = MockServer()
        let session = await server.startedSession()
        defer { session.stop() }
        session.markLocallyViewed("c-dev")
        session.members["c-dev"]?.notifyProps["mark_unread"] = "mention"
        for key in ChannelMention.keys {
            let post = Fixtures.post(key, channel: "c-dev", user: "u2", message: key, createAt: 1000)
            session.apply(Fixtures.posted(post, mentions: ["me1"]))
        }
        #expect(session.unread(channelId: "c-dev") == .none)
        session.members["c-dev"]?.notifyProps["ignore_channel_mentions"] = "off"
        let wide = Fixtures.post("wide", channel: "c-dev", user: "u2", message: "@all", createAt: 1100)
        session.apply(Fixtures.posted(wide, mentions: ["me1"]))
        #expect(session.unread(channelId: "c-dev").mentions == 1)
        #expect(session.teamUnread(teamId: "t1") == .none)
        session.members["c-dev"]?.notifyProps["mark_unread"] = "all"
        #expect(session.teamUnread(teamId: "t1") == ChannelUnread(unread: true, mentions: 1))
    }

    @Test func silentPostsAndWebhookMessagesRespectServerFlags() async {
        let session = await MockServer().startedSession()
        defer { session.stop() }
        session.markLocallyViewed("c-dev")
        let box = NotificationBox()
        session.onNotification = { box.items.append($0) }
        func send(_ id: String, user: String = "u2", props: [String: Any] = [:]) {
            let post = Fixtures.post(id, channel: "c-dev", user: user, message: "@alice", createAt: 1000, props: props)
            session.apply(Fixtures.posted(post, mentions: ["me1"]))
        }
        send("silent", props: ["silent_notification": true])
        #expect(session.unread(channelId: "c-dev") == .none)
        send("forced", props: ["silent_notification": true, "force_notification": true])
        send("webhook", user: "me1", props: ["from_webhook": "true"])
        session.statuses["me1"] = .outOfOffice
        send("absent")
        #expect(box.items.map(\.postId) == ["forced", "webhook"])
        #expect(session.teamUnread(teamId: "t1").mentions == 3)
        session.channels["c-dev"]?.deleteAt = 1001
        #expect(session.teamUnread(teamId: "t1") == .none)
        session.members["c-dm"]?.mentionCount = 1
        session.users["u2"]?.deleteAt = 1001
        #expect(session.directUnread == .none)
    }

    @Test func desktopNoneKeepsUnreadDotAndMentionCount() async {
        let session = await MockServer().startedSession()
        defer { session.stop() }
        session.markLocallyViewed("c-dev")
        session.members["c-dev"]?.notifyProps["desktop"] = "none"
        let box = NotificationBox()
        session.onNotification = { box.items.append($0) }
        session.apply(Fixtures.posted(Fixtures.post("plain", channel: "c-dev", user: "u2", message: "hello", createAt: 1000)))
        #expect(session.teamUnread(teamId: "t1") == ChannelUnread(unread: true))
        let tag = Fixtures.post("tag", channel: "c-dev", user: "u2", message: "@alice", createAt: 1100)
        session.apply(Fixtures.posted(tag, mentions: ["me1"]))
        #expect(session.teamUnread(teamId: "t1") == ChannelUnread(unread: true, mentions: 1))
        #expect(box.items.isEmpty)
    }
}
