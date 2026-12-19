import Foundation

extension ServerSession {
    @discardableResult
    func beginNavigation() -> Int {
        navigationRevision += 1
        return navigationRevision
    }

    public func switchTeam(id: String) async {
        guard id != currentTeamId else {
            beginNavigation()
            return
        }
        await selectTeam(id)
    }

    public func switchChannel(id: String) async {
        guard id != currentChannelId else {
            beginNavigation()
            await markCurrentChannelViewedIfUnread()
            return
        }
        await selectChannel(id)
    }

    public func team(named name: String) -> Team? {
        teams.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
            ?? teams.first { $0.displayName.caseInsensitiveCompare(name) == .orderedSame }
    }

    public func channel(named name: String, teamId: String) -> Channel? {
        let candidates = channels.values.filter { $0.teamId == teamId || $0.type.isDirectOrGroup }
        return candidates.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
            ?? candidates.first { $0.displayName.caseInsensitiveCompare(name) == .orderedSame }
    }

    @discardableResult
    public func open(teamName: String, channelName: String? = nil) async -> Bool {
        guard let team = team(named: teamName) else { return false }
        guard let channelName, !channelName.isEmpty else {
            await selectTeam(team.id, channelId: currentTeamId == team.id ? currentChannelId : nil)
            return currentTeamId == team.id
        }
        let revision = beginNavigation()
        guard await ensureTeamLoaded(team.id), revision == navigationRevision,
              let channel = channel(named: channelName, teamId: team.id) else { return false }
        await selectTeam(team.id, channelId: channel.id)
        return currentTeamId == team.id && currentChannelId == channel.id
    }

    public func openJoinedChannel(teamName: String, name: String, group: Bool) async -> Bool {
        guard let team = teams.first(where: { $0.name == teamName }) else { return false }
        let revision = beginNavigation()
        let loaded = await ensureTeamLoaded(team.id)
        guard revision == navigationRevision, !Task.isCancelled else { return true }
        guard loaded, let channel = channels.values.first(where: { channel in
            guard channel.name == name, members[channel.id] != nil else { return false }
            return group ? channel.type == .group : !channel.type.isDirectOrGroup && channel.teamId == team.id
        }) else { return false }
        await selectTeam(team.id, channelId: channel.id)
        return true
    }

    public func openPermalink(postId: String) async -> Post? {
        let revision = beginNavigation()
        do {
            let post: Post
            if let cached = posts[postId] {
                post = cached
            } else {
                post = try await client.post(id: postId)
                guard revision == navigationRevision, !deletedPostIds.contains(post.id) else { return nil }
                store(post)
            }
            let channel: Channel
            if let cached = channels[post.channelId] {
                channel = cached
            } else {
                channel = try await client.channel(id: post.channelId)
                guard revision == navigationRevision else { return nil }
                if channels[channel.id] == nil { channels[channel.id] = channel }
            }
            if !channel.teamId.isEmpty, channel.teamId != currentTeamId {
                guard await ensureTeamLoaded(channel.teamId) else { return nil }
            }
            await selectChannel(channel.id, revision: revision)
            guard revision == navigationRevision, currentChannelId == channel.id else { return nil }
            return posts[post.id]
        } catch {
            report(error, silently: revision != navigationRevision)
            return nil
        }
    }

    @discardableResult
    public func openDirect(username: String, teamName: String? = nil) async -> Bool {
        let name = username.hasPrefix("@") ? String(username.dropFirst()) : username
        let revision = beginNavigation()
        let teamId = teamName.flatMap { team(named: $0)?.id }
        if let teamId, teamId != currentTeamId {
            guard await ensureTeamLoaded(teamId), revision == navigationRevision else { return false }
        }
        var found = users.values.first { $0.username.caseInsensitiveCompare(name) == .orderedSame }
        if found == nil { found = try? await client.usersByUsernames([name]).first }
        guard let user = found, revision == navigationRevision else { return false }
        users[user.id] = user
        await openDirect(userId: user.id, teamId: teamId, revision: revision)
        return revision == navigationRevision && currentChannel?.directPartnerId(me: myId) == user.id
    }

    func ensureTeamLoaded(_ teamId: String) async -> Bool {
        guard teams.contains(where: { $0.id == teamId }) else { return false }
        if loadedTeams.contains(teamId) { return true }
        let revision = navigationRevision
        do {
            try await loadTeam(teamId)
            return teams.contains(where: { $0.id == teamId })
        } catch {
            report(error, silently: revision != navigationRevision)
            return false
        }
    }
}
