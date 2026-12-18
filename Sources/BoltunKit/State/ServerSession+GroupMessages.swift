import Foundation

extension ServerSession {
    public static let groupRecipientLimit = 7

    public func openGroup(recipientIds: [String]) async -> Bool {
        clearError()
        let account = client.cacheID
        let recipients = Set(recipientIds)
        guard !myId.isEmpty, !recipients.contains(myId), !recipients.contains(""),
              recipients.count == recipientIds.count, (2...Self.groupRecipientLimit).contains(recipients.count),
              !recipients.contains(where: { users[$0]?.isDeactivated == true }) else {
            lastError = "Choose 2 to 7 available people."
            return false
        }
        let revision = beginNavigation()
        func isCurrent() -> Bool {
            account == client.cacheID && revision == navigationRevision && !Task.isCancelled
        }
        do {
            let channel = try await client.createGroupChannel(userIds: [myId] + recipientIds)
            guard isCurrent() else { return false }
            guard channel.type == .group, !channel.id.isEmpty else { throw APIError.invalidResponse }
            if members[channel.id] == nil {
                let member = try await client.channelMember(channelId: channel.id)
                guard isCurrent() else { return false }
                guard member.channelId == channel.id, member.userId == myId else { throw APIError.invalidResponse }
                if members[channel.id] == nil { members[channel.id] = member }
            }
            if channels[channel.id] == nil { channels[channel.id] = channel }
            if hiddenDirectChannelIds.contains(channel.id) {
                let preference = Preference(userId: myId, category: PreferenceCategory.groupChannelShow, name: channel.id, value: "true")
                try await client.savePreferences(userId: myId, [preference])
                guard isCurrent(), members[channel.id]?.userId == myId else { return false }
                applyPreferences([preference])
            }
            guard members[channel.id]?.userId == myId, channels[channel.id]?.type == .group,
                  channels[channel.id]?.isArchived == false else { return false }
            await selectChannel(channel.id, revision: revision)
            return isCurrent() && currentChannelId == channel.id
        } catch {
            if isCurrent() { report(error) }
            return false
        }
    }
}
