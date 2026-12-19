import AppKit
import SwiftUI
import Testing
@testable import BoltunKit
@testable import BoltunUI

@MainActor
struct MainLayoutTests {
    func height(_ view: some View, width: CGFloat = 700) -> CGFloat {
        let hosting = NSHostingView(rootView: view.frame(width: width))
        hosting.layoutSubtreeIfNeeded()
        return hosting.fittingSize.height
    }

    @Test func workspaceZoomScalesTextAndControlsTogether() {
        var environment = EnvironmentValues()
        let standard = environment.interfaceScale
        #expect(13.5 * standard.text == 14.25)
        #expect(standard.size(36) == 40)
        #expect(standard.size(30) == 33)
        environment.fontScale = 0.9
        #expect(environment.interfaceScale.size(36) == 36)
        #expect(abs(environment.interfaceScale.text - 0.95) < 0.001)
        environment.fontScale = 1.2
        #expect(environment.interfaceScale.railWidth > standard.railWidth)
        #expect(environment.interfaceScale.size(36) == 48)
        environment.fontScale = 2
        #expect(environment.interfaceScale.text * 13.5 == 28.5)
        #expect(environment.interfaceScale.controls == 1.4)
        environment.fontScale = 0.7
        #expect(environment.interfaceScale.controls == 0.9)
    }

    @Test func panesFitTheWindowAndReturnToTheirRequestedWidths() {
        let standard = InterfaceScale(zoom: 1)
        let sidebar = standard.size(250)
        let pane = standard.size(400)
        let narrow = WorkspaceColumns(width: 900 - standard.railWidth - 1, sidebar: sidebar, pane: pane)
        #expect(narrow.sidebar == 200)
        #expect(narrow.pane == 300)
        #expect(narrow.channel + narrow.sidebar + narrow.pane + standard.railWidth + 3 == 900)
        let medium = WorkspaceColumns(width: 920, sidebar: sidebar, pane: pane)
        #expect(medium.sidebar + medium.pane + 2 + 380 == 920)
        let wide = WorkspaceColumns(width: 1200, sidebar: sidebar, pane: pane)
        #expect(wide.sidebar == sidebar && wide.pane == pane)
        let zoomedOut = WorkspaceColumns(width: 1200, sidebar: 130, pane: 195)
        #expect(zoomedOut.sidebar == 200 && zoomedOut.pane == 300)
        let zoomedIn = WorkspaceColumns(width: 1600, sidebar: 500, pane: 800)
        #expect(zoomedIn.sidebar == 380 && zoomedIn.pane == 640)
        let hidden = WorkspaceColumns(width: 850, sidebar: nil, pane: pane)
        #expect(hidden.sidebar == 0 && hidden.pane == pane)
        let closed = WorkspaceColumns(width: 850, sidebar: sidebar, pane: nil)
        #expect(closed.sidebar == sidebar && closed.pane == 0)
    }

    @Test func narrowChannelMovesSearchBelowTheTitle() throws {
        let workspace = Fixture.workspace()
        let channel = try #require(workspace.session.currentChannel)
        let compact = ChannelHeader(workspace: workspace, channel: channel, compact: true)
        let regular = ChannelHeader(workspace: workspace, channel: channel)
        #expect(height(compact, width: 326) > height(regular))
    }

    @Test func zoomChangesNativeEditorAndSidebarRow() throws {
        let workspace = Fixture.workspace()
        let state = workspace.composer(for: ComposerTarget(channelId: "town"))
        let row = try #require(SidebarRowModel.make(channelId: "town", session: workspace.session))
        let sidebar = SidebarRow(row: row, workspace: workspace) {}
        #expect(height(sidebar.environment(\.fontScale, 1.2)) > height(sidebar))
        let host = NSHostingView(rootView: ComposerTextView(state: state).environment(\.fontScale, 1.0))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 420, height: 90), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer {
            window.contentView = nil
            window.close()
        }
        MainSnapshot.pump(0.1)
        let editor = try #require(DebugAutomation.editors(in: host).first)
        #expect(editor.fontSize == 14.25)
        host.rootView = ComposerTextView(state: state).environment(\.fontScale, 1.2)
        MainSnapshot.pump(0.1)
        #expect(abs((DebugAutomation.editors(in: host).first?.fontSize ?? 0) - 17.1) < 0.001)
    }

    @Test func hoverDoesNotChangeRowHeight() {
        let workspace = Fixture.workspace()
        let context = workspace.timelineContext(lastViewedAt: 0, showReplyContext: true)
        let posts = Fixture.townPosts()
        for (index, post) in posts.enumerated() {
            let previous = index > 0 ? posts[index - 1] : nil
            for continuation in [false, true] {
                let model = TimelineBuilder.row(for: post, previous: previous, continuation: continuation, context: context)
                let resting = height(MessageRow(model: model, workspace: workspace))
                let hovered = height(MessageRow(model: model, workspace: workspace, hovering: true))
                #expect(resting == hovered, "post \(post.id) continuation \(continuation)")
                #expect(resting > 0)
            }
        }
    }
}

struct InlineCodeStyleTests {
    @Test func stylesOnlyCodeRuns() {
        var text = AttributedString("run ")
        var code = AttributedString("swift test")
        code.inlinePresentationIntent = .code
        text.append(code)
        text.append(AttributedString(" now"))
        let styled = InlineCodeStyle.apply(text, scale: 1)
        let runs = Array(styled.runs)
        #expect(runs.count == 3)
        #expect(runs[0].backgroundColor == nil && runs[0].font == nil)
        #expect(runs[1].backgroundColor == Theme.inlineCodeBackground)
        #expect(runs[1].font == Theme.codeFont(scale: 1))
        #expect(runs[2].backgroundColor == nil)
        #expect(String(styled.characters) == "run swift test now")
        let plain = AttributedString("plain")
        #expect(InlineCodeStyle.apply(plain, scale: 2) == plain)
    }
}

@MainActor
struct MainWindowLogicTests {
    let teams = [Team(id: "t1", name: "one", displayName: "One"), Team(id: "t2", name: "two", displayName: "Two")]

    @Test func selectionRestorePrefersRememberedTeamAndChannel() {
        let server = ServerConfig(name: "S", url: URL(string: "http://s.test")!, lastTeamId: "t2", lastChannelByTeam: ["t2": "c9", "t1": "c1"])
        let target = SelectionRestore.target(teams: teams, server: server)
        #expect(target?.teamId == "t2")
        #expect(target?.channelId == "c9")
    }

    @Test func selectionRestoreFallsBackToFirstTeam() {
        let stale = ServerConfig(name: "S", url: URL(string: "http://s.test")!, lastTeamId: "gone", lastChannelByTeam: ["t1": "c1"])
        #expect(SelectionRestore.target(teams: teams, server: stale)?.teamId == "t1")
        #expect(SelectionRestore.target(teams: teams, server: stale)?.channelId == "c1")
        #expect(SelectionRestore.target(teams: teams, server: nil)?.teamId == "t1")
        #expect(SelectionRestore.target(teams: teams, server: nil)?.channelId == nil)
        #expect(SelectionRestore.target(teams: [], server: stale) == nil)
    }

    @Test func windowTitleFollowsChannelAndServer() async {
        let (model, session) = Fixture.appModel()
        #expect(WindowTitle.text(model: AppModel(store: MemoryAppStateStore(), credentials: MemoryCredentialStore(), transport: Fixture.transport())) == "Boltun")
        await model.selectServer(at: 0)
        #expect(WindowTitle.text(model: model) == "Town Square — Acme Corp")
        session.currentChannelId = nil
        #expect(WindowTitle.text(model: model) == "Acme Corp")
    }
}
