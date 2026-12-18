import Foundation

extension ServerSession {
    public func canForwardPost(_ post: Post) -> Bool {
        guard connection == .connected, canSavePost(post), post.type.isEmpty, !post.userId.isEmpty,
              post.pendingPostId != post.id, post.message.contains(where: { !$0.isWhitespace }),
              let source = channels[post.channelId], canForwardTo(source),
              let team = currentTeam, !team.name.isEmpty,
              client.baseURL.user == nil, client.baseURL.password == nil,
              client.baseURL.query == nil, client.baseURL.fragment == nil else { return false }
        if post.isReply, let root = posts[post.rootId] {
            guard !root.isBurnOnRead, !root.isDeleted, root.channelId == post.channelId else { return false }
        }
        return true
    }

    public func canForwardTo(_ channel: Channel) -> Bool {
        guard !channel.isArchived, members[channel.id]?.userId == myId,
              channel.type.isDirectOrGroup || channel.teamId == currentTeamId else { return false }
        if let partner = channel.directPartnerId(me: myId), users[partner]?.isDeactivated == true { return false }
        return true
    }

    public func forwardedText(postId: String, comment: String) -> String? {
        guard let post = posts[postId], canForwardPost(post), let team = currentTeam else { return nil }
        let link = client.baseURL.appending(path: team.name).appending(path: "pl").appending(path: postId).absoluteString
        let text = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.hasPrefix("/") else { return nil }
        return text.isEmpty ? link : text + "\n" + link
    }

    public func forwardPost(postId: String, to destinationId: String, comment: String) async throws {
        guard let post = posts[postId], let source = channels[post.channelId],
              source.type == .open || source.id == destinationId,
              let destination = channels[destinationId], canForwardTo(destination),
              let text = forwardedText(postId: postId, comment: comment),
              text.unicodeScalars.count <= config.maxPostSize else { throw ForwardError.unavailable }

        let generation = lifecycleGeneration
        let account = client.cacheID
        let navigation = navigationRevision
        let team = currentTeamId
        let origin = currentChannelId
        func checkSession() throws {
            try checkLifecycle(generation)
            guard account == client.cacheID, team == currentTeamId, connection == .connected else { throw CancellationError() }
        }

        do {
            let fresh = try await client.post(id: post.id)
            try checkSession()
            guard fresh.id == postId, fresh.channelId == source.id, fresh.rootId == post.rootId,
                  fresh.userId == post.userId, canForwardPost(fresh) else { throw ForwardError.unavailable }
            if source.id != destinationId {
                let verified = try await client.send(ForwardSource.self, .get, "channels/\(source.id)")
                try checkSession()
                guard verified.id == source.id, verified.type == .open, verified.teamId == team, verified.deleteAt == 0 else {
                    throw ForwardError.unavailable
                }
            }
            guard let current = posts[postId], current.channelId == source.id, channels[source.id]?.type == source.type,
                  forwardedText(postId: postId, comment: comment) == text,
                  let target = channels[destinationId], target.type == destination.type, canForwardTo(target) else {
                throw ForwardError.unavailable
            }

            let result = try await client.createPost(channelId: destinationId, message: text, pendingPostId: nextPendingPostId().id)
            try checkSession()
            guard !result.id.isEmpty, result.channelId == destinationId, result.userId == myId else { throw APIError.invalidResponse }
            guard let channel = channels[destinationId], canForwardTo(channel) else { return }
            receive(post: result)
            ownPostCreated(channelId: destinationId)
            if destinationId != origin, navigation == navigationRevision, origin == currentChannelId {
                await switchChannel(id: destinationId)
            }
        } catch {
            try checkSession()
            report(error, silently: true)
            throw error
        }
    }

    private struct ForwardSource: Decodable {
        let id: String
        let type: ChannelType
        let teamId: String
        let deleteAt: Int64

        enum CodingKeys: String, CodingKey {
            case id, type
            case teamId = "team_id"
            case deleteAt = "delete_at"
        }
    }

    private enum ForwardError: LocalizedError {
        case unavailable

        var errorDescription: String? { "The message or destination is no longer available." }
    }
}
