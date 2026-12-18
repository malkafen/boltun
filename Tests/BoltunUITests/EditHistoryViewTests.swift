import AppKit
import Testing
@testable import BoltunKit
@testable import BoltunUI

@MainActor @Suite struct EditHistoryViewTests {
    @Test func historyRendersWithFileNamesAndDoesNotFetchEmbeddedImages() async throws {
        let transport = Fixture.transport()
        let workspace = Fixture.workspace(transport: transport)
        let session = workspace.session
        let current = try #require(session.posts["p4"])
        let path = "posts/p4/edit_history"
        let original = #"""
        [{"id":"prior","original_id":"p4","channel_id":"town","user_id":"me","create_at":100,"delete_at":200,
          "message":"![image](https://example.com/previous.png)","metadata":{"files":[{"id":"f1","name":"example.txt"}]}}]
        """#
        transport.on("GET", path, json: original)
        let target = EditHistoryTarget(id: current.id, account: session.client.cacheID)
        let sheet = EditHistorySheet(workspace: workspace, target: target)
        let image = await MainSnapshot.render(sheet, size: CGSize(width: 510, height: 410))
        #expect(MainSnapshot.distinctColors(image, samples: 68) > 5)
        #expect(transport.requests("GET", path).count == 1)
        #expect(transport.requests.count == 1)
        #expect(session.posts["prior"] == nil)
        session.updateToken(nil)
        await MainSnapshot.render(sheet, size: CGSize(width: 510, height: 410))
        #expect(transport.requests.count == 1)
    }

    @Test(arguments: [403, 404, 503])
    func restrictedAndFailedRequestsDoNotLoop(status: Int) async {
        let transport = Fixture.transport()
        let workspace = Fixture.workspace(transport: transport)
        let path = "posts/p4/edit_history"
        transport.on("GET", path, status: status, json: "{}")
        let target = EditHistoryTarget(id: "p4", account: workspace.session.client.cacheID)
        let sheet = EditHistorySheet(workspace: workspace, target: target)
        await MainSnapshot.render(sheet, size: CGSize(width: 510, height: 410))
        #expect(transport.requests("GET", path).count == 1)
        #expect(workspace.visibleError == nil)
    }

    @Test func labelsDistinguishOriginalEditedAndCurrentVersions() throws {
        let workspace = Fixture.workspace()
        var post = try #require(workspace.session.posts["p4"])
        #expect(EditHistoryRow(version: MessageVersion(post), current: true, calendar: workspace.calendar).title == "Current")
        #expect(EditHistoryRow(version: MessageVersion(post), current: false, calendar: workspace.calendar).title == "Edited")
        post.editAt = 0
        #expect(EditHistoryRow(version: MessageVersion(post), current: false, calendar: workspace.calendar).title == "Original")
    }
}
