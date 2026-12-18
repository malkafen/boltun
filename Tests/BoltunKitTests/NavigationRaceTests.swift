import Foundation
import Testing
@testable import BoltunKit

@MainActor
@Suite struct NavigationRaceTests {
    let teamPath = "users/me/teams/t2/channels"

    func holdTeam(_ server: MockServer) -> Gate {
        let gate = Gate()
        server.hold("GET", teamPath, gate: gate) { _ in
            .object([Fixtures.channel("c-beta", team: "t2", name: "town-square")])
        }
        return gate
    }

    @Test func explicitTeamSwitchWinsOverDelayedRestore() async {
        let server = MockServer()
        let gate = holdTeam(server)
        let session = await server.startedSession(team: nil)
        defer { session.stop() }
        let selection = Task { await session.selectTeam("t2") }
        #expect(await eventually { server.transport.count("GET", teamPath) == 1 })
        await session.restoreTeam("t1", channelId: nil)
        await gate.open()
        await selection.value
        #expect(session.currentTeamId == "t2")
        #expect(session.currentChannelId == "c-beta")
    }

    @Test func threadModeChangeDiscardsInFlightIncrementalLoad() async {
        let server = MockServer()
        let session = await server.startedSession()
        defer { session.stop() }
        let gate = Gate()
        server.holdPosts("c-town", gate: gate)
        server.transport.reset()
        let pending = Task { await session.selectChannel("c-town") }
        #expect(await eventually { server.transport.count("GET", "channels/c-town/posts") == 1 })
        await session.selectChannel("c-dev")
        await session.setCollapsedThreads(!session.collapsedThreads)
        let back = Task { await session.selectChannel("c-town") }
        #expect(await eventually { server.transport.count("GET", "channels/c-town/posts") == 2 })
        await gate.open()
        await pending.value
        await back.value
        #expect(session.timelines["c-town"]?.loaded == true)
        #expect(!session.timelinePosts(channelId: "c-town").isEmpty)
    }

    @Test func failedTeamLoadKeepsThePreviousTeamAndChannel() async {
        let server = MockServer()
        server.transport.on("GET", teamPath, .error(500, message: "offline"))
        let session = await server.startedSession()
        defer { session.stop() }
        await session.selectTeam("t2")
        #expect(session.currentTeamId == "t1")
        #expect(session.currentChannelId == "c-town")
        #expect(session.lastError == "offline")
    }

    @Test(arguments: [false, true])
    func reselectingTheCurrentTeamOrChannelCancelsPendingSwitch(reselectChannel: Bool) async {
        let server = MockServer()
        let gate = holdTeam(server)
        let session = await server.startedSession()
        defer { session.stop() }
        await session.selectChannel("c-dev")
        let slow = Task { await session.switchTeam(id: "t2") }
        #expect(await eventually { server.transport.count("GET", teamPath) == 1 })
        #expect(session.currentTeamId == "t1")
        if reselectChannel {
            await session.switchChannel(id: "c-dev")
        } else {
            await session.switchTeam(id: "t1")
        }
        await gate.open()
        await slow.value
        #expect(session.currentTeamId == "t1")
        #expect(session.currentChannelId == "c-dev")
        #expect(server.viewedChannels == ["c-town", "c-dev"])
    }

    @Test func channelLinkCannotOverrideNewerSelection() async {
        let server = MockServer()
        let gate = holdTeam(server)
        let session = await server.startedSession()
        defer { session.stop() }
        let slow = Task { await session.open(teamName: "beta", channelName: "town-square") }
        #expect(await eventually { server.transport.count("GET", teamPath) == 1 })
        await session.selectChannel("c-dev")
        await gate.open()
        #expect(!(await slow.value))
        #expect(session.currentTeamId == "t1")
        #expect(session.currentChannelId == "c-dev")
    }

    @Test func delayedPermalinkCannotOpenAThreadInAnotherChannel() async {
        let server = MockServer()
        let gate = Gate()
        server.hold("GET", "posts/reply", gate: gate) { _ in
            .object(Fixtures.post("reply", channel: "c-town", user: "u2", message: "reply", createAt: 510, rootId: "p5"))
        }
        let session = await server.startedSession()
        defer { session.stop() }
        let slow = Task { await session.openPermalink(postId: "reply") }
        #expect(await eventually { server.transport.count("GET", "posts/reply") == 1 })
        await session.selectChannel("c-dev")
        await gate.open()
        #expect(await slow.value == nil)
        #expect(session.currentChannelId == "c-dev")
    }

    @Test func permalinkIsDiscardedWhenSelectionChangesDuringTimelineLoad() async {
        let server = MockServer()
        let gate = Gate()
        server.holdPosts("c-dev", gate: gate)
        server.transport.on("GET", "posts/dev", object: Fixtures.post("dev", channel: "c-dev", user: "u2", message: "dev", createAt: 300))
        let session = await server.startedSession()
        defer { session.stop() }
        let slow = Task { await session.openPermalink(postId: "dev") }
        #expect(await eventually { server.transport.count("GET", "channels/c-dev/posts") == 1 })
        await session.selectChannel("c-town")
        await gate.open()
        #expect(await slow.value == nil)
        #expect(session.currentChannelId == "c-town")
    }

    @Test func unknownDirectMessageRecipientKeepsSelection() async {
        let server = MockServer()
        server.transport.on("POST", "users/usernames", object: [])
        let session = await server.startedSession()
        defer { session.stop() }
        #expect(!(await session.openDirect(username: "unknown", teamName: "beta")))
        #expect(session.currentTeamId == "t1")
        #expect(session.currentChannelId == "c-town")
    }

    @Test func slowDirectCreationCannotOverrideNewerSelection() async {
        let server = MockServer()
        let gate = Gate()
        server.hold("POST", "channels/direct", gate: gate) { _ in
            .object(Fixtures.channel("c-dm", team: "", type: "D", name: "me1__u2"))
        }
        let session = await server.startedSession()
        defer { session.stop() }
        let slow = Task { await session.openDirect(username: "bob", teamName: "beta") }
        #expect(await eventually { server.transport.count("POST", "channels/direct") == 1 })
        await session.selectChannel("c-dev")
        await gate.open()
        #expect(!(await slow.value))
        #expect(session.channels["c-dm"]?.totalMsgCount == 2)
        #expect(session.currentTeamId == "t1")
        #expect(session.currentChannelId == "c-dev")
    }

    @Test func joiningInTheBackgroundUpdatesOnlyTheOriginalTeam() async {
        let server = MockServer()
        let gate = Gate()
        server.hold("POST", "channels/new/members", gate: gate) { _ in
            .object(Fixtures.member("new", user: "me1"))
        }
        let session = await server.startedSession()
        defer { session.stop() }
        let slow = Task { await session.join(channel: Channel(id: "new", teamId: "t1", name: "new")) }
        #expect(await eventually { server.transport.count("POST", "channels/new/members") == 1 })
        await session.selectTeam("t2")
        await gate.open()
        await slow.value
        #expect(session.members["new"] != nil)
        #expect(session.currentTeamId == "t2")
        #expect(session.currentChannelId == "c-beta")
        #expect(server.transport.count("GET", "users/me/teams/t1/channels/categories") == 2)
        #expect(server.transport.count("GET", "users/me/teams/t2/channels/categories") == 1)
    }

    @Test func reselectingAnUnloadedChannelWaitsAndMarksItViewedOnce() async {
        let server = MockServer()
        let gate = Gate()
        server.holdPosts("c-dev", gate: gate)
        let session = await server.startedSession()
        defer { session.stop() }
        let first = Task { await session.selectChannel("c-dev") }
        #expect(await eventually { server.transport.count("GET", "channels/c-dev/posts") == 1 })
        await session.selectChannel("c-town")
        let second = Task { await session.selectChannel("c-dev") }
        #expect(await eventually { session.currentChannelId == "c-dev" })
        #expect(!server.viewedChannels.contains("c-dev"))
        await gate.open()
        await first.value
        await second.value
        #expect(server.viewedChannels.filter { $0 == "c-dev" }.count == 1)
        #expect(server.transport.count("GET", "channels/c-dev/posts") == 1)
    }

    @Test func failedInitialTimelineDoesNotClearUnreadMessages() async {
        let server = MockServer()
        server.transport.on("GET", "channels/c-dev/posts", .error(500))
        let session = await server.startedSession()
        defer { session.stop() }
        await session.selectChannel("c-dev")
        await session.markCurrentChannelViewedIfUnread()
        #expect(session.members["c-dev"]?.mentionCount == 1)
        #expect(!server.viewedChannels.contains("c-dev"))
    }

    @Test(arguments: [false, true])
    func reopenedThreadIgnoresPreviousRequest(failing: Bool) async {
        let server = MockServer()
        let firstGate = Gate()
        let secondGate = Gate()
        let path = "posts/p5/thread"
        server.hold("GET", path, gate: firstGate) { _ in
            if failing { return .error(500, message: "stale error") }
            return .object(Fixtures.postList([
                Fixtures.post("old", channel: "c-town", user: "u2", message: "old", createAt: 510, rootId: "p5"),
            ]))
        }
        let session = await server.startedSession()
        defer { session.stop() }
        let first = Task { await session.openThread(rootId: "p5") }
        #expect(await eventually { server.transport.count("GET", path) == 1 })
        session.closeThread(rootId: "p5")
        server.hold("GET", path, gate: secondGate) { _ in
            .object(Fixtures.postList([
                Fixtures.post("new", channel: "c-town", user: "u2", message: "new", createAt: 520, rootId: "p5"),
            ]))
        }
        let second = Task { await session.openThread(rootId: "p5") }
        #expect(await eventually { server.transport.count("GET", path) == 2 })
        await firstGate.open()
        await first.value
        #expect(session.threads["p5"]?.isLoading == true)
        #expect(session.posts["old"] == nil)
        #expect(session.lastError == nil)
        await secondGate.open()
        await second.value
        #expect(session.threadPosts(rootId: "p5").map(\.id) == ["new"])
        #expect(session.threads["p5"]?.isLoading == false)
    }

    @Test(arguments: [false, true])
    func lateReadCountsAfterSwitchOrStopAreIgnored(stop: Bool) async {
        let server = MockServer()
        server.readCounts(total: 2, members: ["me1": 2, "u2": 0])
        server.setPosts("c-dm", [Fixtures.post("d1", channel: "c-dm", user: "me1", message: "dm", createAt: 100)])
        let gate = Gate()
        server.hold("GET", "channels/c-dm/members", gate: gate) { _ in
            .object([["user_id": "u2", "msg_count": 0, "msg_count_root": 0]])
        }
        let session = await server.startedSession()
        defer { session.stop() }
        let slow = Task { await session.selectChannel("c-dm") }
        #expect(await eventually { server.memberRequests() == 1 })
        await session.refreshVisibleReadStatus(restartPolling: true)
        if stop { session.stop() } else { await session.selectChannel("c-dev") }
        await gate.open()
        await slow.value
        #expect(server.memberRequests() == 1)
        #expect(session.readCounts["c-dm"] == nil)
        #expect(!session.isPollingReadStatus)
    }
}
