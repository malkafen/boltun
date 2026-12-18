import Foundation

struct PendingMemberAddition {
    let userId: String
    var removed = false
}

extension ServerSession {
    public func canAddMembers(to channel: Channel) -> Bool {
        guard connection == .connected, !channel.id.isEmpty, !channel.teamId.isEmpty, !myId.isEmpty,
              channel.id == currentChannelId, channel.teamId == currentTeamId,
              let current = channels[channel.id], !current.type.isDirectOrGroup, !current.isArchived,
              current.type == channel.type, current.teamId == channel.teamId,
              members[channel.id]?.userId == myId else { return false }
        return true
    }

    public func findInvitees(in channel: Channel, term: String) async throws -> [User] {
        guard !Task.isCancelled, canAddMembers(to: channel), !term.isEmpty else { return [] }
        let account = client.cacheID
        let generation = lifecycleGeneration
        do {
            let results = try await client.send([User].self, .post, "users/search", json: [
                "team_id": channel.teamId, "not_in_channel_id": channel.id, "term": term,
            ])
            guard account == client.cacheID, generation == lifecycleGeneration, canAddMembers(to: channel),
                  !Task.isCancelled else { throw CancellationError() }
            var seen = Set<String>()
            return results.filter { user in
                canAdd(user, to: channel.id) && seen.insert(user.id).inserted
            }
        } catch {
            guard account == client.cacheID, generation == lifecycleGeneration else { throw CancellationError() }
            report(error, silently: true)
            throw error
        }
    }

    private func canAdd(_ user: User, to channelId: String) -> Bool {
        !user.id.isEmpty && !user.username.isEmpty && !user.isDeactivated && user.id != myId &&
            users[user.id]?.isDeactivated != true && channelMembership(channelId: channelId, userId: user.id) == nil
    }

    public func addMember(_ user: User, to channel: Channel) async throws {
        let id = channel.id
        guard canAddMembers(to: channel), canAdd(user, to: id), pendingMemberAdditions[id] == nil,
              !Task.isCancelled else { throw APIError.invalidResponse }
        let account = client.cacheID
        let generation = lifecycleGeneration
        pendingMemberAdditions[id] = PendingMemberAddition(userId: user.id)
        defer { pendingMemberAdditions[id] = nil }
        do {
            let member = try await client.joinChannel(channelId: id, userId: user.id)
            guard account == client.cacheID, generation == lifecycleGeneration, canAddMembers(to: channel),
                  pendingMemberAdditions[id]?.removed == false else { throw CancellationError() }
            guard member.channelId == id, member.userId == user.id else { throw APIError.invalidResponse }
            if users[user.id] == nil { users[user.id] = user }
            channelRoster[id, default: [:]][user.id] = member
        } catch {
            guard account == client.cacheID, generation == lifecycleGeneration else { throw CancellationError() }
            report(error, silently: true)
            throw error
        }
    }
}
