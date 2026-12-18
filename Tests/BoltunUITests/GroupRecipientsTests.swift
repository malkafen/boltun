import BoltunKit
import Testing
@testable import BoltunUI

@Suite @MainActor struct GroupRecipientsTests {
    @Test func selectionSurvivesFilteringAndCapsAtSevenRecipients() {
        let users = (1...8).map { User(id: String($0), username: "user\($0)") }
        var recipients = GroupRecipients()
        recipients.toggle(users[0])
        #expect(!recipients.canOpen)
        for user in users.dropFirst() { recipients.toggle(user) }
        #expect(recipients.canOpen)
        #expect(recipients.users.count == 7)
        #expect(!recipients.canToggle(users[7]))
        recipients.toggle(users[0])
        recipients.toggle(users[7])
        #expect(!recipients.contains(users[0].id))
        #expect(recipients.contains(users[7].id))
    }
}
