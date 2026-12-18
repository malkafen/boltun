import Foundation

extension APIClient {
    func createChannel(_ request: ChannelCreation) async throws -> Channel {
        try await send(Channel.self, .post, "channels", json: [
            "team_id": request.teamId, "display_name": request.displayName, "name": request.name,
            "purpose": request.purpose, "type": request.type.rawValue,
        ])
    }
}

extension ServerSession {
    @discardableResult
    public func createChannel(_ request: ChannelCreation) async throws -> Channel {
        guard request.validationError == nil, request.teamId == currentTeamId, !myId.isEmpty else {
            throw APIError.invalidResponse
        }
        try Task.checkCancellation()
        let generation = lifecycleGeneration
        let account = client.cacheID
        let revision = beginNavigation()
        removalsDuringCreation[revision] = []
        defer { removalsDuringCreation[revision] = nil }
        let channel: Channel
        do {
            channel = try await client.createChannel(request)
        } catch {
            try checkLifecycle(generation)
            guard account == client.cacheID else { throw CancellationError() }
            report(error, silently: true)
            throw error
        }
        try checkLifecycle(generation)
        guard account == client.cacheID, teams.contains(where: { $0.id == request.teamId }) else { throw CancellationError() }
        guard !channel.id.isEmpty, channel.teamId == request.teamId, channel.type == request.type, !channel.isArchived else {
            throw APIError.invalidResponse
        }
        guard removalsDuringCreation[revision]?.contains(channel.id) != true else { return channel }
        if channels[channel.id] == nil { channels[channel.id] = channel }
        if members[channel.id] == nil {
            members[channel.id] = ChannelMember(channelId: channel.id, userId: myId)
        }
        await reloadCategories(teamId: request.teamId)
        try checkLifecycle(generation)
        guard account == client.cacheID else { throw CancellationError() }
        if currentTeamId == request.teamId, members[channel.id] != nil, channels[channel.id]?.isArchived == false {
            await selectChannel(channel.id, revision: revision)
        }
        return channel
    }
}
