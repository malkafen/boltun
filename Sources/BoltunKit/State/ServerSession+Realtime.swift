import Foundation

extension ServerSession {
    func startRealtime(token: String) {
        guard realtime == nil else { return }
        let client = realtimeFactory(self.client.webSocketURL, token)
        realtime = client
        realtimeTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            await client.start()
            for await event in client.events {
                guard !Task.isCancelled, let self, self.realtime === client else { return }
                await self.handle(realtime: event)
            }
        }
    }

    public func reconnectRealtime() {
        guard let realtime else { return }
        Task { await realtime.reconnectNow() }
    }

    func handle(realtime event: RealtimeEvent) async {
        guard connection == .connected || connection == .reconnecting else { return }
        let generation = lifecycleGeneration
        switch event {
        case .connected(let needsResync):
            connection = .connected
            if needsResync {
                await resync()
                guard generation == lifecycleGeneration else { return }
                await refreshPresence()
            }
            Task {
                guard generation == lifecycleGeneration else { return }
                await refreshVisibleReadStatus(restartPolling: true)
            }
        case .disconnected:
            connection = .reconnecting
            Task {
                guard generation == lifecycleGeneration else { return }
                await verifySession()
            }
        case .event(let event):
            apply(event)
        }
    }

    func verifySession() async {
        let generation = lifecycleGeneration
        do {
            _ = try await client.me()
        } catch {
            guard generation == lifecycleGeneration else { return }
            report(error, silently: true)
        }
    }

    func resync() async {
        let generation = lifecycleGeneration
        for id in timelines.keys where id != currentChannelId {
            timelines[id]?.loaded = false
        }
        do {
            try await loadInitial()
        } catch {
            guard generation == lifecycleGeneration else { return }
            report(error)
            return
        }
        for rootId in threads.keys {
            guard generation == lifecycleGeneration else { return }
            if threads[rootId] != nil { await openThread(rootId: rootId) }
        }
    }

    public func apply(_ event: WebSocketEvent) {
        switch event.event {
        case WebSocketEventType.ephemeralMessage:
            receiveEphemeral(event)
        case WebSocketEventType.posted:
            handlePosted(event)
        case WebSocketEventType.postEdited:
            handlePostEdited(event)
        case WebSocketEventType.postDeleted:
            if let post = event.embedded(Post.self, "post") {
                if post.type == PostType.ephemeral {
                    dismissEphemeral(id: post.id)
                } else {
                    removePost(post.id, fallback: post)
                }
            }
        case WebSocketEventType.reactionAdded, WebSocketEventType.reactionRemoved:
            if let reaction = event.embedded(Reaction.self, "reaction") {
                let added = event.event == WebSocketEventType.reactionAdded
                applyReaction(reaction, added: added)
                if added { readStatusActivity(channelId: event.channelId, userId: reaction.userId) }
            }
        case WebSocketEventType.typing:
            handleTyping(event)
        case WebSocketEventType.channelViewed:
            if let channelId = event.string("channel_id") { viewedElsewhere([channelId]) }
        case WebSocketEventType.multipleChannelsViewed:
            viewedElsewhere(Array((event.data["channel_times"]?.objectValue ?? [:]).keys))
        case WebSocketEventType.postUnread:
            handlePostUnread(event)
        case WebSocketEventType.channelCreated, WebSocketEventType.directAdded, WebSocketEventType.groupAdded, WebSocketEventType.channelRestored:
            let channelId = event.string("channel_id") ?? event.channelId
            Task { await self.refreshChannel(channelId) }
        case WebSocketEventType.channelUpdated:
            if let channel = event.embedded(Channel.self, "channel") {
                channels[channel.id] = channel
                agentReader?.revalidate()
            } else {
                Task { await self.refreshChannel(event.channelId) }
            }
        case WebSocketEventType.channelDeleted:
            let channelId = event.string("channel_id") ?? event.channelId
            if var channel = channels[channelId] {
                channel.deleteAt = event.data["delete_at"]?.doubleValue.map { Int64(clamping: $0) } ?? now().mattermostMillis
                channels[channelId] = channel
                agentReader?.revalidate()
            }
        case WebSocketEventType.channelMemberUpdated:
            if let member = event.embedded(ChannelMember.self, "channelMember") {
                if member.userId == myId {
                    members[member.channelId] = member
                }
                applyRosterChange(member)
            }
        case WebSocketEventType.userAdded:
            if event.string("user_id") == myId {
                Task { await self.refreshChannel(event.channelId) }
            }
        case WebSocketEventType.userRemoved:
            let channelId = event.string("channel_id") ?? event.channelId
            if event.broadcast.userId == myId || event.string("user_id") == myId {
                removeChannelMembership(channelId)
            } else if let userId = event.string("user_id") {
                removeFromRoster(channelId: channelId, userId: userId)
            }
        case WebSocketEventType.userUpdated:
            if let user = event.embedded(User.self, "user") {
                users[user.id] = user
                if user.id == myId { me = user }
            }
        case WebSocketEventType.statusChange:
            if let userId = event.string("user_id"), let raw = event.string("status"), let status = UserStatusValue(rawValue: raw) {
                statuses[userId] = status
            }
        case WebSocketEventType.addedToTeam:
            Task { await self.refreshTeams() }
        case WebSocketEventType.leaveTeam:
            if event.string("user_id") == myId { Task { await self.refreshTeams() } }
        case WebSocketEventType.updateTeam:
            if let team = event.embedded(Team.self, "team"), let index = teams.firstIndex(where: { $0.id == team.id }) {
                teams[index] = team
                teams = Self.sortedTeams(teams)
            }
        case WebSocketEventType.preferencesChanged:
            if let list = event.embedded([Preference].self, "preferences") { applyPreferences(list) }
        case WebSocketEventType.preferencesDeleted:
            if let list = event.embedded([Preference].self, "preferences") {
                for preference in list {
                    preferences.removeAll { $0.category == preference.category && $0.name == preference.name }
                }
            }
        case WebSocketEventType.sidebarCategoryCreated, WebSocketEventType.sidebarCategoryUpdated,
             WebSocketEventType.sidebarCategoryDeleted, WebSocketEventType.sidebarCategoryOrderUpdated:
            handleCategoryEvent(event)
        case WebSocketEventType.emojiAdded:
            if let emoji = event.embedded(CustomEmoji.self, "emoji") { customEmojis[emoji.name] = emoji }
        case WebSocketEventType.threadFollowChanged:
            applyFollowChange(event)
        case WebSocketEventType.postAcknowledgementAdded, WebSocketEventType.postAcknowledgementRemoved:
            handleAcknowledgementEvent(event, added: event.event == WebSocketEventType.postAcknowledgementAdded)
        case WebSocketEventType.postRevealed:
            handlePostRevealed(event)
        case WebSocketEventType.postBurned:
            handlePostBurned(event)
        case WebSocketEventType.burnOnReadAllRevealed:
            handleBurnOnReadAllRevealed(event)
        default:
            break
        }
    }

    func handlePostEdited(_ event: WebSocketEvent) {
        guard let post = event.embedded(Post.self, "post"), !deletedPostIds.contains(post.id) else { return }
        if post.type == PostType.ephemeral {
            if ephemeralPosts.contains(where: { $0.id == post.id }) { receiveEphemeral(event) }
            return
        }
        agentReader?.remove(post.id, includingReplies: false)
        readStatusActivity(channelId: post.channelId, userId: post.userId)
        guard posts[post.id] != nil || timelines[post.channelId]?.loaded == true else { return }
        var merged = post
        if let old = posts[post.id] {
            if old.updateAt > post.updateAt { return }
            if merged.metadata.reactions.isEmpty { merged.metadata.reactions = old.metadata.reactions }
            merged = merged.mergingThreadSummary(from: old).mergingReadInfo(from: old)
        }
        if (posts[post.id]?.isPinned ?? false) != merged.isPinned {
            pinRevisions[post.channelId, default: 0] += 1
        }
        posts[post.id] = merged
        trackBurnOnRead(merged)
    }

    func handleTyping(_ event: WebSocketEvent) {
        let userId = event.string("user_id") ?? ""
        guard !userId.isEmpty, userId != myId else { return }
        let key = typingKey(channelId: event.channelId, parentId: event.string("parent_id") ?? "")
        let stamp = now()
        typing[key, default: [:]][userId] = stamp
        readStatusActivity(channelId: event.channelId, userId: userId)
        let timeout = typingTimeout
        Task { [weak self] in
            try? await Task.sleep(for: timeout)
            self?.expireTyping(key: key, userId: userId, stamp: stamp)
        }
        if users[userId] == nil { Task { await self.ensureUsers([userId]) } }
    }

    func expireTyping(key: String, userId: String, stamp: Date) {
        guard typing[key]?[userId] == stamp else { return }
        typing[key]?[userId] = nil
        if typing[key]?.isEmpty == true { typing[key] = nil }
    }

    func clearTyping(channelId: String, parentId: String, userId: String) {
        let key = typingKey(channelId: channelId, parentId: parentId)
        guard typing[key]?[userId] != nil else { return }
        typing[key]?[userId] = nil
        if typing[key]?.isEmpty == true { typing[key] = nil }
    }

    func handlePosted(_ event: WebSocketEvent) {
        guard let post = event.embedded(Post.self, "post") else { return }
        if !post.pendingPostId.isEmpty { discardPending(post.pendingPostId) }
        if posts[post.id] == nil, recentlyEvictedPostIds.contains(post.id) { return }
        let isNew = posts[post.id] == nil && !deletedPostIds.contains(post.id)
        clearTyping(channelId: post.channelId, parentId: post.rootId, userId: post.userId)
        let mentions = event.embedded([String].self, "mentions") ?? []
        let eventTeamId = event.string("team_id").flatMap(\.nonEmpty) ?? event.broadcast.teamId.nonEmpty ?? ""
        let channel = channels[post.channelId]
        let teamId = channel.flatMap { $0.teamId.nonEmpty } ?? eventTeamId
        let channelType = channel?.type ?? ChannelType(rawValue: event.string("channel_type") ?? "") ?? .open
        let mentioned = !myId.isEmpty && mentions.contains(myId) && !ignoresMention(in: post, channelType: channelType)
        let ownPost = post.userId == myId && !post.isFromWebhook
        if isNew { agentReader?.receive(post) }
        let fromOthers = isNew && !ownPost && !post.isDeleted && !post.isSilentNotification
        receive(post: post)
        if ownPost {
            if isNew { ownPostCreated(channelId: post.channelId) }
        } else {
            readStatusActivity(channelId: post.channelId, userId: post.userId)
        }
        applyFollowers(event, post: post, mentioned: mentioned)
        if event.data["set_online"]?.boolValue == true { markActive(userId: post.userId) }
        let membershipUnknown = fromOthers && members[post.channelId] == nil
        if membershipUnknown || (channel == nil && (teamId.isEmpty || loadedTeams.contains(teamId))) {
            let generation = lifecycleGeneration
            Task {
                guard generation == self.lifecycleGeneration else { return }
                await self.refreshChannel(post.channelId)
                guard membershipUnknown, generation == self.lifecycleGeneration, self.members[post.channelId] != nil,
                      !self.deletedPostIds.contains(post.id) else { return }
                let resolvedTeam = self.channels[post.channelId]?.teamId.nonEmpty ?? teamId
                let type = self.channels[post.channelId]?.type ?? channelType
                let counts = mentioned && !self.ignoresMention(in: post, channelType: type)
                self.incrementUnloadedTeam(for: post, teamId: resolvedTeam, channelType: type, mentioned: counts)
                self.notifyIfNeeded(post: post, event: event, teamId: resolvedTeam, mentioned: counts)
            }
        }
        guard fromOthers, !membershipUnknown else { return }
        incrementUnloadedTeam(for: post, teamId: teamId, channelType: channelType, mentioned: mentioned)
        let viewing = currentChannelId == post.channelId && isAppActive()
        if viewing {
            scheduleAutomaticView(channelId: post.channelId)
        } else if channel != nil, var member = members[post.channelId], mentioned || (channelType.isDirectOrGroup && !post.isSystemMessage) {
            member.mentionCount += 1
            if post.rootId.isEmpty { member.mentionCountRoot += 1 }
            members[post.channelId] = member
        }
        notifyIfNeeded(post: post, event: event, teamId: teamId, mentioned: mentioned)
    }

    private func scheduleAutomaticView(channelId: String) {
        guard automaticViews.updateValue(true, forKey: channelId) == nil else { return }
        let generation = lifecycleGeneration
        Task {
            defer {
                if generation == lifecycleGeneration { automaticViews[channelId] = nil }
            }
            while generation == lifecycleGeneration, automaticViews[channelId] == true,
                  currentChannelId == channelId, isAppActive(), !manuallyUnread.contains(channelId),
                  unreadRequests[channelId] == nil {
                automaticViews[channelId] = false
                await markViewed(channelId: channelId)
            }
        }
    }

    private func ignoresMention(in post: Post, channelType: ChannelType) -> Bool {
        guard !channelType.isDirectOrGroup, let me, members[post.channelId] != nil,
              notifySettings(channelId: post.channelId).ignoresChannelMentions(user: me) else { return false }
        return ChannelMention.isChannelWideOnly(message: post.message, user: me)
    }

    private func incrementUnloadedTeam(for post: Post, teamId: String, channelType: ChannelType, mentioned: Bool) {
        guard !teamId.isEmpty, !loadedTeams.contains(teamId), !channelType.isDirectOrGroup,
              !isMuted(channelId: post.channelId), ReadStatus.countsTowardsTotal(post) else { return }
        var unread = teamUnreads[teamId] ?? TeamUnread(teamId: teamId)
        unread.msgCount += 1
        if mentioned { unread.mentionCount += 1 }
        if !post.isReply {
            unread.msgCountRoot += 1
            if mentioned { unread.mentionCountRoot += 1 }
        } else if mentioned {
            unread.threadMentionCount += 1
        }
        teamUnreads[teamId] = unread
    }

    func notifyIfNeeded(post: Post, event: WebSocketEvent, teamId: String, mentioned: Bool) {
        guard let me, let member = members[post.channelId], channels[post.channelId]?.isArchived != true else { return }
        let channel = channels[post.channelId]
        let channelType = channel?.type ?? ChannelType(rawValue: event.string("channel_type") ?? "") ?? .open
        let isThreadReply = collapsedThreads && post.isReply
        let viewing = isAppActive() && (isThreadReply ? threads[post.rootId] != nil : currentChannelId == post.channelId)
        let followers = isThreadReply ? event.embedded([String].self, "followers") : nil
        let shouldNotify = NotificationPolicy.shouldNotify(
            post: post,
            channelType: channelType,
            mentioned: mentioned,
            me: me,
            member: member,
            myStatus: statuses[myId],
            isViewingChannel: viewing,
            isTeamMuted: notificationsSuppressed(teamId: teamId, channelType: channelType),
            isThreadReply: isThreadReply,
            isFollowingThread: followers?.contains(myId) ?? (mentioned || isFollowing(threadId: post.threadId))
        )
        guard shouldNotify else { return }
        let sender = event.string("sender_name").flatMap(\.nonEmpty).map { $0.hasPrefix("@") ? String($0.dropFirst()) : $0 } ?? displayName(for: post)
        let channelTitle = channel.map { displayName(channel: $0) } ?? event.string("channel_display_name") ?? ""
        let title = channelType == .direct ? sender : channelTitle
        let preview = NotificationPolicy.preview(post.message)
        let body = channelType == .direct ? preview : "\(sender): \(preview)"
        onNotification?(MentionNotification(
            serverId: serverId,
            teamId: teamId.isEmpty ? (currentTeamId ?? "") : teamId,
            channelId: post.channelId,
            postId: post.id,
            rootId: post.rootId,
            title: title,
            body: preview.isEmpty ? "Sent an attachment" : body
        ))
    }

    func handlePostUnread(_ event: WebSocketEvent) {
        let channelId = event.channelId
        guard var member = members[channelId] else { return }
        if let id = event.string("post_id"), let request = unreadPostsInFlight[id] {
            guard unreadRequests[channelId] == request else { return }
        }
        unreadRequests[channelId] = nil
        member.msgCount = event.data["msg_count"]?.intValue ?? member.msgCount
        member.msgCountRoot = event.data["msg_count_root"]?.intValue ?? member.msgCountRoot
        member.mentionCount = event.data["mention_count"]?.intValue ?? member.mentionCount
        member.mentionCountRoot = event.data["mention_count_root"]?.intValue ?? member.mentionCountRoot
        member.urgentMentionCount = event.data["urgent_mention_count"]?.intValue ?? member.urgentMentionCount
        member.lastViewedAt = event.data["last_viewed_at"]?.doubleValue.map { Int64(clamping: $0) } ?? member.lastViewedAt
        members[channelId] = member
        manuallyUnread.insert(channelId)
        timelines[channelId]?.lastViewedAtOnOpen = member.lastViewedAt
    }

    func viewedElsewhere(_ channelIds: [String]) {
        var unknown = false
        for channelId in channelIds {
            if let request = unreadRequests[channelId] { viewedDuringUnread.insert(request) }
            manuallyUnread.remove(channelId)
            if members[channelId] != nil && channels[channelId] != nil {
                markLocallyViewed(channelId)
            } else {
                unknown = true
            }
        }
        if unknown { Task { await self.refreshTeamUnreads() } }
    }

    func markLocallyViewed(_ channelId: String) {
        guard let channel = channels[channelId], var member = members[channelId] else { return }
        member.msgCount = channel.totalMsgCount
        member.msgCountRoot = channel.totalMsgCountRoot
        member.mentionCount = 0
        member.mentionCountRoot = 0
        member.urgentMentionCount = 0
        member.lastViewedAt = max(member.lastViewedAt, channel.lastPostAt)
        members[channelId] = member
    }

    func refreshChannel(_ channelId: String) async {
        guard !channelId.isEmpty else { return }
        let generation = lifecycleGeneration
        do {
            async let channelRequest = client.channel(id: channelId)
            async let memberRequest = client.channelMember(channelId: channelId)
            let (channel, member) = try await (channelRequest, memberRequest)
            guard generation == lifecycleGeneration, channel.id == channelId, member.channelId == channelId, member.userId == myId else { return }
            channels[channelId] = channel
            members[channelId] = member
            if let partner = channel.directPartnerId(me: myId) { await ensureUsers([partner]) }
            let teamIds = channel.teamId.isEmpty ? Array(loadedTeams) : [channel.teamId]
            for teamId in teamIds where loadedTeams.contains(teamId) {
                await reloadCategories(teamId: teamId)
            }
        } catch {
            guard generation == lifecycleGeneration else { return }
            report(error, silently: true)
        }
    }

    func refreshTeams() async {
        guard let list = await quietly({ try await client.myTeams() }) else { return }
        teams = Self.sortedTeams(list)
        await refreshTeamUnreads()
        let remaining = Set(teams.map(\.id))
        loadedTeams = loadedTeams.intersection(remaining)
        Task { await self.loadRemainingTeams() }
        if let teamId = currentTeamId, !remaining.contains(teamId) {
            if let first = orderedTeams.first {
                await selectTeam(first.id)
            } else {
                currentTeamId = nil
                currentChannelId = nil
                onSelectionChange?(nil, nil)
            }
        }
    }
}
