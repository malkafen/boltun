import Foundation
import Observation

public enum ConnectionState: Equatable, Sendable {
    case idle
    case connecting
    case connected
    case reconnecting
    case unauthorized
    case failed(String)
}

extension Duration {
    var seconds: TimeInterval {
        let parts = components
        return TimeInterval(parts.seconds) + TimeInterval(parts.attoseconds) / 1e18
    }
}

public struct ChannelTimeline: Equatable, Sendable {
    public var postIds: [String] = []
    public var hasMoreOlder = true
    public var isLoading = false
    public var loaded = false
    public var lastViewedAtOnOpen: Int64 = 0
    public var unreadCountOnOpen = 0

    public init() {}
}

public struct ThreadState: Equatable, Sendable {
    public var rootId: String
    public var postIds: [String] = []
    public var isLoading = false

    public init(rootId: String) {
        self.rootId = rootId
    }
}

@MainActor
@Observable
public final class ServerSession {
    public let serverId: UUID
    @ObservationIgnored weak var agentReader: AgentReader?
    public internal(set) var client: APIClient
    public var connection: ConnectionState = .idle
    public internal(set) var me: User?
    public internal(set) var config = ClientConfig(values: [:])
    public internal(set) var license = ClientLicense(values: [:])
    public internal(set) var teams: [Team] = []
    public internal(set) var teamUnreads: [String: TeamUnread] = [:]
    public internal(set) var currentTeamId: String?
    public internal(set) var currentChannelId: String?
    public internal(set) var channels: [String: Channel] = [:]
    public internal(set) var members: [String: ChannelMember] = [:]
    public internal(set) var categories: [String: [ChannelCategory]] = [:]
    public internal(set) var users: [String: User] = [:]
    public internal(set) var statuses: [String: UserStatusValue] = [:]
    public internal(set) var preferences: [Preference] = [] {
        didSet {
            let saved = Set(preferences.lazy.filter { $0.category == PreferenceCategory.flaggedPost && $0.value == "true" }.map(\.name))
            guard saved != savedPostIds else { return }
            for id in savedPostRequests.keys where saved.contains(id) != savedPostIds.contains(id) {
                savedPostRequests[id] = nil
            }
            savedPostIds = saved
        }
    }
    public private(set) var savedPostIds = Set<String>()
    var savedPostRequests: [String: UUID] = [:]
    public internal(set) var posts: [String: Post] = [:]
    var searchResultIds: [String] = []
    @ObservationIgnored private var searchRevision = 0
    public internal(set) var ephemeralPosts: [Post] = []
    public internal(set) var timelines: [String: ChannelTimeline] = [:]
    public internal(set) var threads: [String: ThreadState] = [:]
    public internal(set) var typing: [String: [String: Date]] = [:]
    public internal(set) var customEmojis: [String: CustomEmoji] = [:]
    public internal(set) var lastError: String?
    public internal(set) var pendingPostIds: Set<String> = []
    public internal(set) var pendingPins: Set<String> = []
    public internal(set) var pinRevisions: [String: Int] = [:]
    public internal(set) var collapsedThreads = false
    public internal(set) var channelMemberCounts: [String: Int] = [:]
    public internal(set) var pendingReminderPostIds = Set<String>()
    public internal(set) var revealingPostIds: Set<String> = []
    public internal(set) var readCounts: [String: [MemberReadCount]] = [:]
    public internal(set) var readStatusEnabled = true
    public internal(set) var channelRoster: [String: [String: ChannelMember]] = [:]
    public internal(set) var teamRoster: [String: [String: TeamMember]] = [:]
    public internal(set) var lastActivity: [String: Int64] = [:]
    public var teamLayout = TeamLayout() {
        didSet { if teamLayout != oldValue { onTeamLayoutChange?(teamLayout) } }
    }

    @ObservationIgnored var drafts: TextDrafts?
    @ObservationIgnored var imageCache: ImageDiskCache?
    @ObservationIgnored public var onNotification: ((MentionNotification) -> Void)?
    @ObservationIgnored public var onUnauthorized: (() -> Void)?
    @ObservationIgnored public var onSelectionChange: ((String?, String?) -> Void)?
    @ObservationIgnored public var onTeamLayoutChange: ((TeamLayout) -> Void)?
    @ObservationIgnored public var isAppActive: () -> Bool = { true }
    @ObservationIgnored public var now: () -> Date = Date.init
    @ObservationIgnored public var typingTimeout: Duration = .seconds(6)
    @ObservationIgnored public var presenceInterval: Duration = .seconds(60)
    @ObservationIgnored public var presenceRecentPostLimit = 100
    @ObservationIgnored public var presenceBatchLimit = 200
    @ObservationIgnored var presenceTask: Task<Void, Never>?
    @ObservationIgnored var burnOnReadTask: Task<Void, Never>?
    @ObservationIgnored public var readStatusPollInterval: Duration = .seconds(30)
    @ObservationIgnored public var readStatusMaxPollInterval: Duration = .seconds(120)
    @ObservationIgnored var readStatusPollTask: Task<Void, Never>?
    @ObservationIgnored var readStatusPollChannelId: String?
    @ObservationIgnored var readStatusRefreshing = Set<String>()
    @ObservationIgnored var readStatusQueued = Set<String>()
    @ObservationIgnored var readStatusRestartPending = false
    @ObservationIgnored var requestedStatsChannelIds = Set<String>()
    @ObservationIgnored var requestedStatusIds = Set<String>()
    @ObservationIgnored var refreshedProfileIds = Set<String>()
    @ObservationIgnored var pendingMemberAdditions: [String: PendingMemberAddition] = [:]
    @ObservationIgnored var requestedMemberships = Set<String>()
    @ObservationIgnored let realtimeFactory: (URL, String) -> RealtimeClient
    @ObservationIgnored var realtime: RealtimeClient?
    @ObservationIgnored var realtimeTask: Task<Void, Never>?
    @ObservationIgnored private(set) var lifecycleGeneration = 0
    @ObservationIgnored var pendingUserIds = Set<String>()
    @ObservationIgnored var requestedUserIds = Set<String>()
    @ObservationIgnored var lastTypingSent: [String: Date] = [:]
    var loadedTeams = Set<String>()
    @ObservationIgnored var loadingRemainingTeams = false
    @ObservationIgnored private var selectingTeam: Int?
    @ObservationIgnored private var restoringSelection: Task<Void, Never>?
    @ObservationIgnored var navigationRevision = 0
    @ObservationIgnored var channelSelectionRevision = 0
    @ObservationIgnored var channelLoads: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var timelineRequests: [String: UUID] = [:]
    @ObservationIgnored var threadRequests: [String: UUID] = [:]
    @ObservationIgnored var teamLoads: [String: Task<Void, Error>] = [:]
    @ObservationIgnored var removalsDuringCreation: [Int: Set<String>] = [:]
    @ObservationIgnored var lastPendingMillis: Int64 = 0
    @ObservationIgnored var deletedPostIds = Set<String>()
    var manuallyUnread = Set<String>()
    @ObservationIgnored var unreadPostsInFlight: [String: UUID] = [:]
    @ObservationIgnored var viewedDuringUnread = Set<UUID>()
    @ObservationIgnored var unreadRequests: [String: UUID] = [:]
    @ObservationIgnored var automaticViews: [String: Bool] = [:]
    @ObservationIgnored var categoryWrites: [String: Int] = [:]
    @ObservationIgnored var staleCategoryTeams = Set<String>()
    @ObservationIgnored var categoryRevisions: [String: Int] = [:]
    @ObservationIgnored let pageSize: Int
    @ObservationIgnored var inactiveChannelLimit = 20
    @ObservationIgnored var inactivePostLimit = 120
    @ObservationIgnored var recentChannels: [String] = []
    @ObservationIgnored var nextHistorySweep = 256
    @ObservationIgnored var recentlyEvictedPostIds = Set<String>()
    @ObservationIgnored public var unreadPageLimit = 10
    @ObservationIgnored public var preloadsTeams = true

    public init(
        serverId: UUID,
        client: APIClient,
        pageSize: Int = 60,
        realtimeFactory: ((URL, String) -> RealtimeClient)? = nil
    ) {
        self.serverId = serverId
        self.client = client
        self.pageSize = pageSize
        self.realtimeFactory = realtimeFactory ?? { url, token in RealtimeClient(url: url, token: token) }
    }

    public var myId: String { me?.id ?? "" }

    public var nameDisplay: NameDisplaySetting {
        let value = preferences.first { $0.category == PreferenceCategory.displaySettings && $0.name == PreferenceName.nameFormat }?.value
        return NameDisplaySetting(preference: value ?? config.teammateNameDisplay)
    }

    public var currentTeam: Team? { teams.first { $0.id == currentTeamId } }

    public var teamSections: TeamSections { teamLayout.sections(teams) }

    public var orderedTeams: [Team] { teamLayout.ordered(teams) }

    public func isFavorite(teamId: String) -> Bool { teamLayout.isFavorite(teamId) }

    public func moveTeam(_ teamId: String, to targetId: String) {
        teamLayout.move(teamId, to: targetId, in: teams)
    }

    public func moveTeamToEnd(_ teamId: String, favorite: Bool) {
        teamLayout.moveToEnd(teamId, favorite: favorite, in: teams)
    }

    public func setFavorite(teamId: String, favorite: Bool) {
        teamLayout.setFavorite(teamId, favorite, in: teams)
    }

    public var currentChannel: Channel? { currentChannelId.flatMap { channels[$0] } }

    public func displayName(userId: String) -> String {
        guard let user = users[userId] else { return userId == myId ? (me?.username ?? "") : "Someone" }
        return user.displayName(nameDisplay)
    }

    public func displayName(for post: Post) -> String {
        post.overrideUsername ?? displayName(userId: post.userId)
    }

    public func displayName(channel: Channel) -> String {
        switch channel.type {
        case .direct:
            guard let partner = channel.directPartnerId(me: myId) else { return channel.displayName }
            let name = displayName(userId: partner)
            return partner == myId ? "\(name) (you)" : name
        default:
            return channel.displayName.isEmpty ? channel.name : channel.displayName
        }
    }

    public func unread(channelId: String) -> ChannelUnread {
        guard let channel = channels[channelId] else { return .none }
        let value = SidebarBuilder.unread(channel: channel, member: members[channelId], collapsedThreads: collapsedThreads)
        if notificationsSuppressed(teamId: channel.teamId, channelType: channel.type) && value.mentions == 0 { return .none }
        return value
    }

    private func aggregateUnread(matching include: (Channel) -> Bool) -> ChannelUnread {
        var result = ChannelUnread()
        for channel in channels.values where include(channel) && !channel.isArchived {
            guard let member = members[channel.id], !member.isMuted else { continue }
            if let partner = channel.directPartnerId(me: myId), users[partner]?.isDeactivated == true { continue }
            let value = SidebarBuilder.unread(channel: channel, member: member, collapsedThreads: collapsedThreads)
            result.unread = result.unread || value.unread
            result.mentions += member.mentionCount
        }
        return result
    }

    public func teamUnread(teamId: String) -> ChannelUnread {
        guard !isMuted(teamId: teamId) else { return .none }
        if loadedTeams.contains(teamId) {
            return aggregateUnread { $0.teamId == teamId && !$0.type.isDirectOrGroup }
        }
        guard let value = teamUnreads[teamId] else { return .none }
        let hasMessages = collapsedThreads ? value.msgCountRoot > 0 : value.msgCount > 0
        if preloadsTeams { return ChannelUnread(unread: hasMessages) }
        if collapsedThreads {
            return ChannelUnread(unread: hasMessages || value.threadCount > 0, mentions: value.mentionCountRoot + value.threadMentionCount)
        }
        return ChannelUnread(unread: hasMessages, mentions: value.mentionCount)
    }

    public var directUnread: ChannelUnread {
        aggregateUnread { $0.type.isDirectOrGroup }
    }

    public var totalUnread: ChannelUnread {
        var result = directUnread
        for team in teams {
            let unread = teamUnread(teamId: team.id)
            result.unread = result.unread || unread.unread
            result.mentions += unread.mentions
        }
        return result
    }

    public var hiddenDirectChannelIds: Set<String> {
        var hidden = Set<String>()
        for preference in preferences where preference.value == "false" {
            if preference.category == PreferenceCategory.directChannelShow {
                for (id, channel) in channels where channel.type == .direct && channel.directPartnerId(me: myId) == preference.name {
                    hidden.insert(id)
                }
            } else if preference.category == PreferenceCategory.groupChannelShow {
                hidden.insert(preference.name)
            }
        }
        return hidden
    }

    public var sidebar: [SidebarSection] {
        guard let teamId = currentTeamId else { return [] }
        let teamChannels = channels.filter { $0.value.teamId == teamId || $0.value.type.isDirectOrGroup }
        let teamMembers = members.filter { teamChannels[$0.key] != nil }
        return SidebarBuilder.sections(
            categories: categories[teamId] ?? [],
            channels: teamChannels,
            members: teamMembers,
            hiddenDirect: hiddenDirectChannelIds,
            displayName: { [unowned self] in self.displayName(channel: $0) },
            currentChannelId: currentChannelId,
            directMessageLimit: SidebarBuilder.directMessageLimit(preference: preferenceValue(category: PreferenceCategory.sidebarSettings, name: PreferenceName.limitVisibleDirectMessages)),
            collapsedThreads: collapsedThreads
        )
    }

    public func preferenceValue(category: String, name: String) -> String? {
        preferences.last { $0.category == category && $0.name == name }?.value
    }

    public func isPending(postId: String) -> Bool { pendingPostIds.contains(postId) }

    public func timelinePosts(channelId: String) -> [Post] {
        let list = (timelines[channelId]?.postIds ?? []).compactMap { posts[$0] }
        return collapsedThreads ? list.filter { !$0.isReply } : list
    }

    func belongsInTimeline(_ post: Post) -> Bool {
        !collapsedThreads || !post.isReply
    }

    private func cancelTimelineLoads() {
        for load in channelLoads.values { load.cancel() }
        channelLoads.removeAll()
        for id in timelineRequests.keys { timelines[id]?.isLoading = false }
        timelineRequests.removeAll()
    }

    public func setCollapsedThreads(_ enabled: Bool) async {
        guard collapsedThreads != enabled else { return }
        collapsedThreads = enabled
        cancelTimelineLoads()
        let current = currentChannelId
        for id in timelines.keys where id != current { timelines[id] = nil }
        guard let current, let existing = timelines[current] else { return }
        var reset = ChannelTimeline()
        reset.lastViewedAtOnOpen = existing.lastViewedAtOnOpen
        reset.unreadCountOnOpen = existing.unreadCountOnOpen
        timelines[current] = reset
        await loadLatest(channelId: current)
    }

    public func threadPosts(rootId: String) -> [Post] {
        (threads[rootId]?.postIds ?? []).compactMap { posts[$0] }
    }

    public func typingUsers(channelId: String, parentId: String = "") -> [String] {
        let cutoff = now().addingTimeInterval(-typingTimeout.seconds)
        let key = typingKey(channelId: channelId, parentId: parentId)
        return (typing[key] ?? [:]).filter { $0.value > cutoff && $0.key != myId }.keys.sorted().map { displayName(userId: $0) }
    }

    func typingKey(channelId: String, parentId: String) -> String {
        parentId.isEmpty ? channelId : "\(channelId):\(parentId)"
    }

    public func isFavorite(channelId: String) -> Bool {
        guard let teamId = currentTeamId else { return false }
        return categories[teamId]?.first { $0.type == .favorites }?.channelIds.contains(channelId) ?? false
    }

    public func start() async {
        guard let token = client.token, !token.isEmpty else {
            connection = .unauthorized
            onUnauthorized?()
            return
        }
        switch connection {
        case .connecting, .connected, .reconnecting: return
        default: break
        }
        let generation = lifecycleGeneration
        connection = .connecting
        do {
            try await loadInitial()
            guard lifecycleGeneration == generation, connection == .connecting else { return }
            connection = .connected
            startRealtime(token: token)
            startPresence()
        } catch {
            guard lifecycleGeneration == generation, connection == .connecting else { return }
            if APIError.isCancellation(error) {
                connection = .idle
                return
            }
            let apiError = APIError.wrap(error)
            if apiError.isUnauthorized {
                handleUnauthorized()
            } else {
                connection = .failed(apiError.localizedDescription)
                lastError = apiError.localizedDescription
            }
        }
    }

    public func stop() {
        drafts?.flush()
        stopRealtime()
        connection = .idle
    }

    func stopRealtime() {
        agentReader?.revoke()
        ephemeralPosts.removeAll()
        lifecycleGeneration += 1
        savedPostRequests.removeAll()
        navigationRevision += 1
        selectingTeam = nil
        restoringSelection?.cancel()
        restoringSelection = nil
        for load in teamLoads.values { load.cancel() }
        teamLoads.removeAll()
        cancelTimelineLoads()
        viewedDuringUnread.removeAll()
        unreadRequests.removeAll()
        automaticViews.removeAll()
        unreadPostsInFlight.removeAll()
        stopPresence()
        stopBurnOnReadExpiry()
        stopReadStatusPolling()
        realtimeTask?.cancel()
        realtimeTask = nil
        if let realtime { Task { await realtime.stop() } }
        realtime = nil
    }

    public func updateToken(_ token: String?) {
        if token != client.token {
            agentReader?.revoke()
            ephemeralPosts.removeAll()
            searchResultIds.removeAll()
            searchRevision += 1
        }
        client.token = token
    }

    func report(_ error: Error, silently: Bool = false) {
        if APIError.isCancellation(error) { return }
        let apiError = APIError.wrap(error)
        if apiError.isUnauthorized {
            handleUnauthorized()
        } else if !silently {
            lastError = apiError.localizedDescription
        }
    }

    func handleUnauthorized() {
        guard connection != .idle, connection != .unauthorized else { return }
        connection = .unauthorized
        stopRealtime()
        onUnauthorized?()
    }

    func quietly<T>(_ operation: @MainActor () async throws -> T) async -> T? {
        do {
            return try await operation()
        } catch {
            report(error, silently: true)
            return nil
        }
    }

    nonisolated static func sortedTeams(_ list: [Team]) -> [Team] {
        list.filter { $0.deleteAt == 0 }.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }

    func checkLifecycle(_ generation: Int) throws {
        guard generation == lifecycleGeneration else { throw CancellationError() }
        try Task.checkCancellation()
    }

    func loadInitial() async throws {
        let generation = lifecycleGeneration
        async let meRequest = client.me()
        async let configRequest = client.clientConfig()
        async let teamsRequest = client.myTeams()
        async let unreadRequest = client.myTeamUnreads(collapsedThreads: collapsedThreads)
        async let preferencesRequest = client.preferences()
        let (user, clientConfig, myTeams, unreads, prefs) = try await (meRequest, configRequest, teamsRequest, unreadRequest, preferencesRequest)
        try checkLifecycle(generation)
        me = user
        if let imageCache { client.imageAccount = (imageCache, serverId, user.id) }
        users[user.id] = user
        config = clientConfig
        teams = Self.sortedTeams(myTeams)
        teamUnreads = Dictionary(unreads.map { ($0.teamId, $0) }, uniquingKeysWith: { a, _ in a })
        preferences = prefs
        loadedTeams.removeAll()
        Task { await self.loadLicense() }
        if let teamId = currentTeamId {
            if teams.contains(where: { $0.id == teamId }) {
                try await loadTeam(teamId)
            } else {
                currentTeamId = nil
                currentChannelId = nil
                if let first = orderedTeams.first { await selectTeam(first.id) }
            }
        }
        try checkLifecycle(generation)
        if let channelId = currentChannelId, timelines[channelId] != nil {
            await loadLatest(channelId: channelId, force: true)
        }
        try checkLifecycle(generation)
        Task { await self.loadCustomEmojis() }
        Task { await self.loadRemainingTeams() }
    }

    public func restoreTeam(_ teamId: String, channelId: String?) async {
        guard currentTeamId == nil else { return }
        if let task = restoringSelection { return await task.value }
        guard selectingTeam == nil else { return }
        let revision = navigationRevision
        let task = Task {
            guard !Task.isCancelled, revision == navigationRevision else { return }
            await selectTeam(teamId, channelId: channelId)
        }
        restoringSelection = task
        let generation = lifecycleGeneration
        await task.value
        if generation == lifecycleGeneration { restoringSelection = nil }
    }

    public func selectTeam(_ teamId: String, channelId: String? = nil) async {
        guard teams.contains(where: { $0.id == teamId }) else { return }
        let revision = beginNavigation()
        selectingTeam = revision
        defer {
            if selectingTeam == revision { selectingTeam = nil }
        }
        guard await ensureTeamLoaded(teamId), revision == navigationRevision else { return }
        currentTeamId = teamId
        let requested = channelId.flatMap { id -> String? in
            guard let channel = channels[id], channel.teamId.isEmpty || channel.teamId == teamId else { return nil }
            return id
        }
        if let target = requested ?? defaultChannel(teamId: teamId) {
            await selectChannel(target, revision: revision)
        } else {
            currentChannelId = nil
            onSelectionChange?(currentTeamId, nil)
        }
    }

    func defaultChannel(teamId: String) -> String? {
        if let townSquare = channels.values.first(where: { $0.teamId == teamId && $0.name == "town-square" && members[$0.id] != nil }) {
            return townSquare.id
        }
        return sidebar.flatMap(\.channelIds).first
    }

    func loadRemainingTeams() async {
        guard preloadsTeams, !loadingRemainingTeams else { return }
        loadingRemainingTeams = true
        defer { loadingRemainingTeams = false }
        var failed = Set<String>()
        while let team = teams.first(where: { !loadedTeams.contains($0.id) && !failed.contains($0.id) }) {
            do {
                try await loadTeam(team.id)
            } catch {
                failed.insert(team.id)
                report(error, silently: true)
            }
        }
    }

    func loadTeam(_ teamId: String) async throws {
        let generation = lifecycleGeneration
        let task: Task<Void, Error>
        if let running = teamLoads[teamId] {
            task = running
        } else {
            task = Task {
                defer {
                    if generation == lifecycleGeneration { teamLoads[teamId] = nil }
                }
                try checkLifecycle(generation)
                try await fetchTeam(teamId, generation: generation)
            }
            teamLoads[teamId] = task
        }
        let result = await task.result
        try checkLifecycle(generation)
        try result.get()
    }

    private func fetchTeam(_ teamId: String, generation: Int) async throws {
        async let channelsRequest = client.myChannels(teamId: teamId)
        async let membersRequest = client.myChannelMembers(teamId: teamId)
        async let categoriesRequest = client.myCategories(teamId: teamId)
        let (teamChannels, teamMembers, teamCategories) = try await (channelsRequest, membersRequest, categoriesRequest)
        try checkLifecycle(generation)
        let returned = Set(teamChannels.map(\.id))
        for (id, channel) in channels where !returned.contains(id) && (channel.teamId == teamId || channel.type.isDirectOrGroup) {
            members[id] = nil
        }
        for channel in teamChannels {
            channels[channel.id] = channel
        }
        for member in teamMembers { members[member.channelId] = member }
        agentReader?.revalidate()
        categories[teamId] = teamCategories.sorted
        loadedTeams.insert(teamId)
        var needed: Set<String> = myId.isEmpty ? [] : [myId]
        for channel in teamChannels where channel.type == .direct {
            if let partner = channel.directPartnerId(me: myId) { needed.insert(partner) }
        }
        let ids = Array(needed)
        async let usersLoaded: Void = ensureUsers(ids)
        async let statusesLoaded: Void = refreshMissingStatuses(ids)
        _ = await (usersLoaded, statusesLoaded)
    }

    public func selectChannel(_ channelId: String, previous: String? = nil) async {
        await selectChannel(channelId, previous: previous, revision: beginNavigation())
    }

    func selectChannel(_ channelId: String, previous: String? = nil, revision: Int) async {
        guard revision == navigationRevision else { return }
        let teamId = channels[channelId]?.teamId.nonEmpty ?? currentTeamId
        if let teamId, !loadedTeams.contains(teamId), teams.contains(where: { $0.id == teamId }) {
            guard await ensureTeamLoaded(teamId), revision == navigationRevision else { return }
        }
        let leaving = currentChannelId
        let previousId = previous ?? leaving
        let generation = lifecycleGeneration
        channelSelectionRevision = revision
        currentTeamId = teamId
        currentChannelId = channelId
        if readStatusPollChannelId != channelId { stopReadStatusPolling() }
        unreadRequests[channelId] = nil
        manuallyUnread.remove(channelId)
        onSelectionChange?(currentTeamId, channelId)
        var timeline = timelines[channelId] ?? ChannelTimeline()
        timeline.lastViewedAtOnOpen = members[channelId]?.lastViewedAt ?? 0
        timeline.unreadCountOnOpen = unreadMessageCount(channelId: channelId)
        timelines[channelId] = timeline
        visitHistory(channelId, leaving: leaving)
        await loadSelectedChannel(channelId)
        guard generation == lifecycleGeneration, revision == channelSelectionRevision,
              currentChannelId == channelId, timelines[channelId]?.loaded == true,
              unreadRequests[channelId] == nil, !manuallyUnread.contains(channelId) else { return }
        let previousChannel = previousId == channelId ? "" : (previousId ?? "")
        async let viewed: Void = markViewed(channelId: channelId, previous: previousChannel)
        async let readStatus: Void = refreshReadStatus(channelId: channelId, restartPolling: true)
        _ = await (viewed, readStatus)
    }

    func loadSelectedChannel(_ channelId: String) async {
        if let running = channelLoads[channelId] { return await running.value }
        let generation = lifecycleGeneration
        let task = Task {
            guard !Task.isCancelled, generation == lifecycleGeneration, let timeline = self.timelines[channelId] else { return }
            if timeline.loaded {
                await self.loadNewer(channelId: channelId)
            } else {
                await self.loadLatest(channelId: channelId)
            }
            guard !Task.isCancelled, generation == lifecycleGeneration else { return }
            await self.loadUnreadPosts(channelId: channelId)
        }
        channelLoads[channelId] = task
        defer {
            if channelLoads[channelId] == task { channelLoads[channelId] = nil }
            if currentChannelId != channelId, timelines[channelId] != nil { trimInactiveHistory() }
        }
        await task.value
    }

    public func markViewed(channelId: String, previous: String = "") async {
        guard channels[channelId] != nil else { return }
        unreadRequests[channelId] = nil
        manuallyUnread.remove(channelId)
        markLocallyViewed(channelId)
        do {
            let preservePrevious = manuallyUnread.contains(previous) || unreadRequests[previous] != nil
            try await client.viewChannel(channelId: channelId, previousChannelId: preservePrevious ? "" : previous)
        } catch {
            report(error, silently: true)
        }
    }

    public func canMarkUnread(_ post: Post) -> Bool {
        !myId.isEmpty && members[post.channelId] != nil && !post.isDeleted && !post.isSystemMessage
            && !pendingPostIds.contains(post.id) && !(collapsedThreads && post.isReply)
    }

    public func markUnread(postId: String) async {
        guard let post = posts[postId], canMarkUnread(post) else { return }
        let request = UUID()
        let account = client.cacheID
        unreadRequests[post.channelId] = request
        unreadPostsInFlight[postId] = request
        defer {
            viewedDuringUnread.remove(request)
            if unreadRequests[post.channelId] == request { unreadRequests[post.channelId] = nil }
            if unreadPostsInFlight[postId] == request { unreadPostsInFlight[postId] = nil }
        }
        do {
            let unread = try await client.markPostUnread(userId: myId, postId: postId, collapsedThreads: collapsedThreads)
            guard unreadRequests[post.channelId] == request, client.cacheID == account,
                  members[post.channelId] != nil, unread.channelId == post.channelId else { return }
            if viewedDuringUnread.remove(request) != nil {
                let current = try await client.channelMember(channelId: post.channelId)
                guard unreadRequests[post.channelId] == request, client.cacheID == account,
                      !viewedDuringUnread.contains(request), current.channelId == post.channelId, current.userId == myId,
                      members[post.channelId] != nil, current.lastViewedAt <= unread.lastViewedAt else { return }
            }
            manuallyUnread.insert(post.channelId)
            if var member = members[post.channelId] {
                member.msgCount = unread.msgCount
                member.msgCountRoot = unread.msgCountRoot
                member.mentionCount = unread.mentionCount
                member.mentionCountRoot = unread.mentionCountRoot
                member.urgentMentionCount = unread.urgentMentionCount
                member.lastViewedAt = unread.lastViewedAt
                members[post.channelId] = member
            }
            timelines[post.channelId]?.lastViewedAtOnOpen = unread.lastViewedAt
        } catch {
            guard unreadRequests[post.channelId] == request, client.cacheID == account else { return }
            report(error)
        }
    }

    private func loadPage(channelId: String, page: PostPage, force: Bool = false) async -> PostList? {
        guard !Task.isCancelled, force || timelines[channelId]?.isLoading != true else { return nil }
        let request = UUID()
        timelineRequests[channelId] = request
        timelines[channelId, default: ChannelTimeline()].isLoading = true
        let result: Result<PostList, Error>
        do {
            result = .success(try await client.posts(channelId: channelId, page: page, collapsedThreads: collapsedThreads))
        } catch {
            result = .failure(error)
        }
        guard timelineRequests[channelId] == request else { return nil }
        timelineRequests[channelId] = nil
        guard timelines[channelId] != nil else { return nil }
        timelines[channelId]?.isLoading = false
        switch result {
        case .success(let list):
            return list
        case .failure(let error):
            report(error)
            return nil
        }
    }

    func loadLatest(channelId: String, force: Bool = false) async {
        guard let list = await loadPage(channelId: channelId, page: .latest(perPage: pageSize), force: force),
              var current = timelines[channelId] else { return }
        ingest(list)
        let fetched = list.order.reversed().filter { id in posts[id].map(belongsInTimeline) ?? false }
        let fetchedIds = Set(fetched)
        let newestFetched = fetched.last.flatMap { posts[$0]?.createAt } ?? Int64.min
        let newer = current.postIds.filter { id in
            guard !fetchedIds.contains(id), let post = posts[id] else { return false }
            return post.createAt > newestFetched
        }
        current.postIds = fetched + newer
        current.hasMoreOlder = list.order.count >= pageSize
        current.loaded = true
        timelines[channelId] = current
    }

    public func loadOlder(channelId: String) async {
        guard let timeline = timelines[channelId], timeline.loaded, timeline.hasMoreOlder,
              let oldest = timeline.postIds.first(where: { !pendingPostIds.contains($0) }),
              let list = await loadPage(channelId: channelId, page: .before(postId: oldest, perPage: pageSize)),
              var current = timelines[channelId]
        else { return }
        ingest(list)
        let existing = Set(current.postIds)
        let older = list.order.reversed().filter { id in !existing.contains(id) && (posts[id].map(belongsInTimeline) ?? false) }
        current.postIds.insert(contentsOf: older, at: 0)
        current.hasMoreOlder = list.order.count >= pageSize
        timelines[channelId] = current
        if channelId != currentChannelId { trimInactiveHistory() }
    }

    func syncedAt(channelId: String) -> Int64? {
        var latest: Int64?
        for id in timelines[channelId]?.postIds ?? [] where !pendingPostIds.contains(id) {
            guard let post = posts[id] else { continue }
            latest = max(latest ?? Int64.min, post.createAt, post.updateAt, post.editAt, post.deleteAt)
        }
        return latest
    }

    func loadNewer(channelId: String) async {
        guard timelines[channelId]?.loaded == true, let since = syncedAt(channelId: channelId), since > 0 else {
            await loadLatest(channelId: channelId)
            return
        }
        guard let list = await loadPage(channelId: channelId, page: .since(since)) else { return }
        applyChanges(list)
    }

    func applyChanges(_ list: PostList) {
        let changed = list.posts.values.sorted { $0.createAt == $1.createAt ? $0.id < $1.id : $0.createAt < $1.createAt }
        for post in changed where post.isDeleted { removePost(post.id, fallback: post) }
        let live = changed.filter { !$0.isDeleted }
        ingest(PostList(posts: Dictionary(live.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })))
        for post in live { insertIntoTimeline(post) }
    }

    public func openThread(rootId: String) async {
        let request = UUID()
        threadRequests[rootId] = request
        defer {
            if threadRequests[rootId] == request { threadRequests[rootId] = nil }
        }
        var state = threads[rootId] ?? ThreadState(rootId: rootId)
        state.isLoading = true
        threads[rootId] = state
        do {
            let list = try await client.postThread(postId: rootId, collapsedThreads: collapsedThreads)
            guard threadRequests[rootId] == request, var current = threads[rootId] else { return }
            ingest(list)
            let fetched = list.posts.values.filter { $0.id == rootId || $0.rootId == rootId }.map(\.id)
            let ids = Set(fetched).union(current.postIds)
            current.postIds = ids.compactMap { posts[$0] }
                .sorted { $0.createAt == $1.createAt ? $0.id < $1.id : $0.createAt < $1.createAt }
                .map(\.id)
            current.isLoading = false
            threads[rootId] = current
        } catch {
            guard threadRequests[rootId] == request, threads[rootId] != nil else { return }
            threads[rootId]?.isLoading = false
            report(error)
        }
    }

    public func closeThread(rootId: String) {
        threadRequests[rootId] = nil
        threads[rootId] = nil
    }

    static func normalizedMessage(_ message: String) -> String {
        var text = Substring(message)
        while let last = text.last, last.isWhitespace { text.removeLast() }
        while let first = text.first, first.isNewline { text.removeFirst() }
        return String(text)
    }

    func nextPendingPostId() -> (id: String, millis: Int64) {
        let millis = max(now().mattermostMillis, lastPendingMillis + 1)
        lastPendingMillis = millis
        return ("\(myId):\(millis)", millis)
    }

    @discardableResult
    public func send(
        _ message: String,
        channelId: String,
        rootId: String = "",
        fileIds: [String] = [],
        priority: PostPriority? = nil,
        burnOnRead: Bool = false
    ) async -> Bool {
        let text = Self.normalizedMessage(message)
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !fileIds.isEmpty else { return false }
        guard !burnOnRead || (rootId.isEmpty && canSendBurnOnRead(channelId: channelId)) else {
            lastError = "Burn on read is unavailable here."
            return false
        }
        let sentPriority = effectivePriority(priority, rootId: rootId)
        let postType = burnOnRead ? PostType.burnOnRead : ""
        let pending = nextPendingPostId()
        addPending(Post(
            id: pending.id,
            createAt: pending.millis,
            updateAt: pending.millis,
            userId: myId,
            channelId: channelId,
            rootId: rootId,
            message: text,
            type: postType,
            fileIds: fileIds,
            pendingPostId: pending.id,
            metadata: PostMetadata(priority: sentPriority)
        ))
        do {
            let post = try await client.createPost(
                channelId: channelId,
                message: text,
                rootId: rootId,
                fileIds: fileIds,
                pendingPostId: pending.id,
                priority: sentPriority,
                postType: postType
            )
            discardPending(pending.id)
            receive(post: post)
            if !rootId.isEmpty { markFollowing(threadId: rootId, true) }
            ownPostCreated(channelId: channelId)
            return true
        } catch {
            discardPending(pending.id)
            report(error)
            return false
        }
    }

    func addPending(_ post: Post) {
        pendingPostIds.insert(post.id)
        posts[post.id] = post
        insertIntoTimeline(post)
        if !post.rootId.isEmpty, var thread = threads[post.rootId] {
            thread.postIds.append(post.id)
            threads[post.rootId] = thread
        }
    }

    func discardPending(_ pendingId: String) {
        guard pendingPostIds.remove(pendingId) != nil, let pending = posts.removeValue(forKey: pendingId) else { return }
        timelines[pending.channelId]?.postIds.removeAll { $0 == pendingId }
        if !pending.rootId.isEmpty {
            threads[pending.rootId]?.postIds.removeAll { $0 == pendingId }
        }
    }

    @discardableResult
    public func edit(postId: String, message: String) async -> Bool {
        do {
            receive(post: try await client.patchPost(id: postId, message: message))
            return true
        } catch {
            report(error)
            return false
        }
    }

    public func delete(postId: String) async {
        do {
            try await client.deletePost(id: postId)
            removePost(postId)
        } catch {
            report(error)
        }
    }

    public func toggleReaction(postId: String, emojiName: String) async {
        guard let post = posts[postId], !pendingPostIds.contains(postId) else { return }
        let mine = post.metadata.reactions.contains { $0.userId == myId && $0.emojiName == emojiName }
        do {
            if mine {
                try await client.removeReaction(userId: myId, postId: postId, emojiName: emojiName)
                applyReaction(Reaction(userId: myId, postId: postId, emojiName: emojiName), added: false)
            } else {
                let reaction = try await client.addReaction(userId: myId, postId: postId, emojiName: emojiName)
                applyReaction(reaction, added: true)
            }
        } catch {
            report(error)
        }
    }

    public func upload(channelId: String, filename: String, data: Data, mimeType: String) async -> FileInfo? {
        do {
            return try await client.uploadFile(channelId: channelId, filename: filename, data: data, mimeType: mimeType)
        } catch {
            report(error)
            return nil
        }
    }

    public var searchResults: [Post] {
        searchResultIds.compactMap { id in
            guard let post = posts[id], !post.isDeleted, !deletedPostIds.contains(id),
                  !deletedPostIds.contains(post.rootId) else { return nil }
            return post
        }
    }

    public func search(_ terms: String) async -> [Post] {
        searchRevision += 1
        searchResultIds = []
        guard let teamId = currentTeamId, !terms.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        let revision = searchRevision
        let generation = lifecycleGeneration
        do {
            let results = try await client.searchPosts(teamId: teamId, terms: terms)
            try checkLifecycle(generation)
            guard revision == searchRevision else { return [] }
            let found = results.orderedPosts
            var seen = Set<String>()
            searchResultIds = found.compactMap { post in
                guard !post.isDeleted, !deletedPostIds.contains(post.id), !deletedPostIds.contains(post.rootId),
                      seen.insert(post.id).inserted else { return nil }
                if posts[post.id] == nil || (posts[post.id]?.updateAt ?? 0) < post.updateAt { store(post) }
                return post.id
            }
            await ensureUsers(found.map(\.userId))
            await ensureChannels(found.map(\.channelId))
            try checkLifecycle(generation)
            guard revision == searchRevision else { return [] }
            return searchResults
        } catch {
            if revision == searchRevision, generation == lifecycleGeneration { report(error) }
            return []
        }
    }

    public func autocompleteUsers(_ prefix: String, channelId: String?) async -> [User] {
        guard let found = await quietly({ try await client.autocompleteUsers(name: prefix, teamId: currentTeamId, channelId: channelId) }) else { return [] }
        for user in found { users[user.id] = user }
        return found
    }

    public func autocompleteChannels(_ prefix: String) async -> [Channel] {
        guard let teamId = currentTeamId else { return [] }
        return await quietly { try await client.autocompleteChannels(teamId: teamId, name: prefix) } ?? []
    }

    public func browsePublicChannels() async -> [Channel] {
        guard let teamId = currentTeamId else { return [] }
        do {
            return try await client.publicChannels(teamId: teamId).filter { !$0.isArchived }
        } catch {
            report(error)
            return []
        }
    }

    public func join(channel: Channel) async {
        let revision = beginNavigation()
        let teamId = channel.teamId.nonEmpty ?? currentTeamId
        do {
            let member = try await client.joinChannel(channelId: channel.id, userId: myId)
            channels[channel.id] = channel
            members[channel.id] = member
            if let teamId { await reloadCategories(teamId: teamId) }
            await selectChannel(channel.id, revision: revision)
        } catch {
            report(error)
        }
    }

    public func leave(channelId: String) async {
        do {
            try await client.leaveChannel(channelId: channelId, userId: myId)
            removeChannelMembership(channelId)
        } catch {
            report(error)
        }
    }

    public func openDirect(userId: String) async {
        await openDirect(userId: userId, teamId: nil, revision: beginNavigation())
    }

    func openDirect(userId: String, teamId: String?, revision: Int) async {
        do {
            let channel = try await client.createDirectChannel(userIds: [myId, userId])
            guard revision == navigationRevision else { return }
            channels[channel.id] = channel
            if members[channel.id] == nil {
                members[channel.id] = await quietly { try await client.channelMember(channelId: channel.id) } ?? ChannelMember(channelId: channel.id, userId: myId)
            }
            await ensureUsers([userId])
            if preferences.contains(where: { $0.category == PreferenceCategory.directChannelShow && $0.name == userId && $0.value == "false" }) {
                await savePreference(category: PreferenceCategory.directChannelShow, name: userId, value: "true")
            }
            guard revision == navigationRevision else { return }
            if let teamId { currentTeamId = teamId }
            await selectChannel(channel.id, revision: revision)
        } catch {
            report(error, silently: revision != navigationRevision)
        }
    }

    public func setFavorite(channelId: String, favorite: Bool) async {
        guard let teamId = currentTeamId, var list = categories[teamId],
              let favoritesIndex = list.firstIndex(where: { $0.type == .favorites })
        else { return }
        var changed: [ChannelCategory] = []
        if favorite {
            guard !list[favoritesIndex].channelIds.contains(channelId) else { return }
            for index in list.indices where list[index].channelIds.contains(channelId) {
                list[index].channelIds.removeAll { $0 == channelId }
                changed.append(list[index])
            }
            list[favoritesIndex].channelIds.insert(channelId, at: 0)
            changed.append(list[favoritesIndex])
        } else {
            guard list[favoritesIndex].channelIds.contains(channelId) else { return }
            list[favoritesIndex].channelIds.removeAll { $0 == channelId }
            changed.append(list[favoritesIndex])
            let targetType: CategoryType = channels[channelId]?.type.isDirectOrGroup == true ? .directMessages : .channels
            if let targetIndex = list.firstIndex(where: { $0.type == targetType }) {
                list[targetIndex].channelIds.insert(channelId, at: 0)
                changed.append(list[targetIndex])
            }
        }
        categories[teamId] = list
        var failed = false
        for category in changed where await quietly({ try await client.updateCategory(category) }) == nil {
            failed = true
        }
        if failed { await reloadCategories(teamId: teamId) }
    }

    public func setCategoryCollapsed(_ categoryId: String, collapsed: Bool) async {
        guard let teamId = currentTeamId, var list = categories[teamId],
              let index = list.firstIndex(where: { $0.id == categoryId })
        else { return }
        list[index].collapsed = collapsed
        categories[teamId] = list
        let category = list[index]
        _ = await quietly { try await client.updateCategory(category) }
    }

    public func savePreference(category: String, name: String, value: String) async {
        let preference = Preference(userId: myId, category: category, name: name, value: value)
        applyPreferences([preference])
        _ = await quietly { try await client.savePreferences(userId: myId, [preference]) }
    }

    public func userTyping(channelId: String, parentId: String = "") {
        let key = typingKey(channelId: channelId, parentId: parentId)
        if let last = lastTypingSent[key], now().timeIntervalSince(last) < 3 { return }
        lastTypingSent[key] = now()
        guard let realtime else { return }
        Task { await realtime.userTyping(channelId: channelId, parentId: parentId) }
    }

    public func setStatus(_ status: UserStatusValue) async {
        guard !myId.isEmpty else { return }
        do {
            try await client.setStatus(userId: myId, status: status)
            statuses[myId] = status
        } catch {
            report(error)
        }
    }

    public func clearError() {
        lastError = nil
    }

    public func ensureUsers(_ ids: [String]) async {
        let missing = Set(ids).subtracting(users.keys).subtracting(requestedUserIds).filter { !$0.isEmpty }
        guard !missing.isEmpty else { return }
        requestedUserIds.formUnion(missing)
        let sorted = missing.sorted()
        var index = 0
        while index < sorted.count {
            let batch = Array(sorted[index..<min(index + 100, sorted.count)])
            index += 100
            do {
                for user in try await client.users(ids: batch) { users[user.id] = user }
            } catch {
                requestedUserIds.subtract(batch)
                report(error, silently: true)
            }
        }
    }

    func ensureChannels(_ ids: [String]) async {
        for id in Set(ids) where channels[id] == nil && !id.isEmpty {
            if let channel = await quietly({ try await client.channel(id: id) }) { channels[id] = channel }
        }
    }

    public func refreshStatuses(_ ids: [String]) async {
        guard !ids.isEmpty, let found = await quietly({ try await client.statuses(userIds: ids) }) else { return }
        for status in found {
            if statuses[status.userId] != status.status { statuses[status.userId] = status.status }
            if lastActivity[status.userId] != status.lastActivityAt { lastActivity[status.userId] = status.lastActivityAt }
        }
    }

    func refreshTeamUnreads() async {
        guard let unreads = await quietly({ try await client.myTeamUnreads(collapsedThreads: collapsedThreads) }) else { return }
        teamUnreads = Dictionary(unreads.map { ($0.teamId, $0) }, uniquingKeysWith: { a, _ in a })
    }

    func loadCustomEmojis() async {
        guard config.enableCustomEmoji else { return }
        var page = 0
        while page < 20 {
            guard let batch = await quietly({ try await client.customEmojis(page: page) }) else { return }
            for emoji in batch { customEmojis[emoji.name] = emoji }
            if batch.count < 200 { return }
            page += 1
        }
    }

    func store(_ post: Post) {
        guard let existing = posts[post.id] else {
            posts[post.id] = post
            return
        }
        if existing.updateAt > post.updateAt { return }
        posts[post.id] = post.mergingThreadSummary(from: existing).mergingReadInfo(from: existing)
    }

    func ingest(_ list: PostList) {
        var userIds = Set<String>()
        for post in list.posts.values where !deletedPostIds.contains(post.id) {
            store(post)
            userIds.insert(post.userId)
            userIds.formUnion(post.participantIds)
            for emoji in post.metadata.emojis { customEmojis[emoji.name] = emoji }
            for reaction in post.metadata.reactions { userIds.insert(reaction.userId) }
            for acknowledgement in post.metadata.acknowledgements { userIds.insert(acknowledgement.userId) }
            userIds.formUnion(post.metadata.recipients)
            if post.isBurnOnRead { trackBurnOnRead(posts[post.id] ?? post) }
        }
        let ids = userIds.filter { users[$0] == nil }
        if !ids.isEmpty { Task { await self.ensureUsers(Array(ids)) } }
        let authors = list.posts.values.filter { $0.overrideUsername == nil }.map(\.userId)
        if authors.contains(where: { statuses[$0] == nil }) { Task { await self.refreshMissingStatuses(authors) } }
    }

    func insertIntoTimeline(_ post: Post) {
        guard belongsInTimeline(post), var timeline = timelines[post.channelId], !timeline.postIds.contains(post.id) else { return }
        if timeline.loaded, timeline.hasMoreOlder, let first = timeline.postIds.first.flatMap({ posts[$0] }), post.createAt < first.createAt {
            return
        }
        let index = timeline.postIds.lastIndex { (posts[$0]?.createAt ?? 0) <= post.createAt }.map { $0 + 1 } ?? 0
        timeline.postIds.insert(post.id, at: index)
        timelines[post.channelId] = timeline
    }

    func receive(post: Post) {
        guard !deletedPostIds.contains(post.id) else { return }
        let existed = posts[post.id] != nil || recentlyEvictedPostIds.contains(post.id)
        if posts.count >= nextHistorySweep, post.channelId != currentChannelId {
            trimInactiveHistory()
        }
        store(post)
        for emoji in post.metadata.emojis { customEmojis[emoji.name] = emoji }
        if post.isBurnOnRead { trackBurnOnRead(posts[post.id] ?? post) }
        insertIntoTimeline(post)
        if !post.rootId.isEmpty, var thread = threads[post.rootId], !thread.postIds.contains(post.id) {
            thread.postIds.append(post.id)
            threads[post.rootId] = thread
        }
        if !existed, !post.rootId.isEmpty, var root = posts[post.rootId] {
            root.replyCount += 1
            root.lastReplyAt = max(root.lastReplyAt, post.createAt)
            root.participantIds.removeAll { $0 == post.userId }
            root.participantIds.append(post.userId)
            posts[post.rootId] = root
        }
        if !existed, var channel = channels[post.channelId] {
            channel.lastPostAt = max(channel.lastPostAt, post.createAt)
            let counted = ReadStatus.countsTowardsTotal(post) && !post.isSilentNotification && !post.isDeleted
            if counted { channel.totalMsgCount += 1 }
            if post.rootId.isEmpty {
                if counted { channel.totalMsgCountRoot += 1 }
                channel.lastRootPostAt = max(channel.lastRootPostAt, post.createAt)
            }
            channels[post.channelId] = channel
            if post.userId == myId, !post.isFromWebhook, !post.isSystemMessage, !post.isDeleted,
               !manuallyUnread.contains(post.channelId), unreadRequests[post.channelId] == nil {
                markLocallyViewed(post.channelId)
            }
        }
        if users[post.userId] == nil {
            let id = post.userId
            Task { await self.ensureUsers([id]) }
        }
    }

    func removePost(_ postId: String, fallback: Post? = nil) {
        guard !deletedPostIds.contains(postId), let post = posts[postId] ?? fallback else { return }
        agentReader?.remove(postId)
        deletedPostIds.insert(postId)
        posts[postId] = nil
        timelines[post.channelId]?.postIds.removeAll { $0 == postId }
        if post.rootId.isEmpty {
            threads[postId] = nil
            let replies = Set(posts.values.filter { $0.rootId == postId }.map(\.id))
            guard !replies.isEmpty else { return }
            timelines[post.channelId]?.postIds.removeAll { replies.contains($0) }
            for reply in replies {
                posts[reply] = nil
                pendingPostIds.remove(reply)
            }
        } else {
            threads[post.rootId]?.postIds.removeAll { $0 == postId }
            if var root = posts[post.rootId] {
                root.replyCount = max(0, root.replyCount - 1)
                posts[post.rootId] = root
            }
        }
    }

    func applyReaction(_ reaction: Reaction, added: Bool) {
        guard var post = posts[reaction.postId] else { return }
        post.metadata.reactions.removeAll { $0.userId == reaction.userId && $0.emojiName == reaction.emojiName }
        if added { post.metadata.reactions.append(reaction) }
        posts[reaction.postId] = post
        if added, users[reaction.userId] == nil {
            let userId = reaction.userId
            Task { await self.ensureUsers([userId]) }
        }
    }

    func applyPreferences(_ list: [Preference]) {
        for preference in list {
            if let index = preferences.firstIndex(where: { $0.category == preference.category && $0.name == preference.name }) {
                preferences[index] = preference
            } else {
                preferences.append(preference)
            }
        }
    }

    func removeChannelMembership(_ channelId: String) {
        if agentReader?.channels.contains(channelId) == true { agentReader?.revoke() }
        ephemeralPosts.removeAll { $0.channelId == channelId }
        members[channelId] = nil
        timelines[channelId] = nil
        for request in removalsDuringCreation.keys { removalsDuringCreation[request]?.insert(channelId) }
        readCounts[channelId] = nil
        for (teamId, list) in categories {
            categories[teamId] = list.map { category in
                var category = category
                category.channelIds.removeAll { $0 == channelId }
                return category
            }
        }
        if currentChannelId == channelId, let teamId = currentTeamId {
            currentChannelId = nil
            if let next = defaultChannel(teamId: teamId) {
                Task { await self.selectChannel(next) }
            } else {
                onSelectionChange?(teamId, nil)
            }
        }
    }
}
