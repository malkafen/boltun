import AppKit
import SwiftUI
import Testing
@testable import BoltunKit
@testable import BoltunUI

@MainActor
struct ConversationHeaderTests {
    @Test func directProfileTargetsOnlyTheOtherParticipantOrSelf() throws {
        for (name, user) in [("alice__me", "alice"), ("me__alice", "alice"), ("me__me", "me")] {
            let channel = Channel(id: "dm", type: .direct, name: name)
            let header = try #require(ProfilePresentation.direct(channel, me: "me", surface: .header))
            let intro = try #require(ProfilePresentation.direct(channel, me: "me", surface: .intro))
            #expect(header.request == ProfilePopoverRequest(userId: user, channelId: "dm"))
            #expect(header.anchor == ProfileAnchor(surface: .header, kind: .avatar, id: "dm"))
            #expect(intro.anchor != header.anchor)
            #expect(intro.request == header.request)
        }
        for name in ["", "__me", "me__", "bob__alice", "alice__me__bob"] {
            let channel = Channel(id: "bad", type: .direct, name: name)
            #expect(ProfilePresentation.direct(channel, me: "me", surface: .header) == nil)
        }
        for type in [ChannelType.open, .private, .group] {
            let channel = Channel(id: "other", type: type, name: "alice__me")
            #expect(ProfilePresentation.direct(channel, me: "me", surface: .header) == nil)
        }
    }

    @Test func messageInCurrentConversationFocusesExistingDraft() async throws {
        let transport = Fixture.transport()
        let workspace = Fixture.workspace(transport: transport)
        workspace.session.currentChannelId = "dm-alice"
        let channel = try #require(workspace.session.currentChannel)
        let profile = try #require(ProfilePresentation.direct(channel, me: "me", surface: .header))
        let composer = workspace.composer(for: ComposerTarget(channelId: channel.id))
        composer.userEdited(text: "draft", cursor: 5)
        let focus = composer.focusRevision
        workspace.showProfile(profile.request, anchor: profile.anchor)
        await workspace.messageFromProfile(profile.request)
        #expect(workspace.profilePopover == nil)
        #expect(composer.focusRevision == focus + 1)
        #expect(composer.text == "draft")
        #expect(transport.requests("POST", "channels/direct").isEmpty)
    }

    @Test func descriptionsKeepLinksAndRemoveDuplicatePurpose() {
        var channel = Channel(id: "a", name: "a", header: " [Docs](https://example.org)\n ", purpose: "  Team @alice ")
        #expect(ChannelDescriptionButton.sections(channel) == ["[Docs](https://example.org)", "Team @alice"])
        channel.purpose = channel.header
        #expect(ChannelDescriptionButton.sections(channel).count == 1)
        channel.header = ""
        #expect(ChannelDescriptionButton.sections(channel) == ["[Docs](https://example.org)"])
    }

    @Test func directHeaderAndIntroductionRenderWithoutPostHistory() async throws {
        let workspace = Fixture.workspace()
        workspace.session.currentChannelId = "dm-alice"
        let channel = try #require(workspace.session.currentChannel)
        let view = VStack(alignment: .leading) {
            ChannelHeader(workspace: workspace, channel: channel)
            ChannelIntro(workspace: workspace, channelId: channel.id)
        }
        for width in [380, 760] {
            let image = await MainSnapshot.render(view.background(Theme.content), size: CGSize(width: width, height: 190), name: "direct-header-\(width)")
            #expect(MainSnapshot.distinctColors(image, samples: 100) > 8)
        }
    }
}
