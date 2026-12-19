import Foundation
import Observation

@MainActor
@Observable
public final class AppModel {
    public private(set) var servers: [ServerConfig]
    public private(set) var sessions: [UUID: ServerSession] = [:]
    public var settings: AppSettings {
        didSet {
            guard settings != oldValue else { return }
            var previous = oldValue
            previous.lastServerId = settings.lastServerId
            if previous == settings {
                scheduleNavigationSave()
                return
            }
            persist()
            if settings.collapsedThreads != oldValue.collapsedThreads { applyCollapsedThreads() }
            if settings.showReadStatus != oldValue.showReadStatus { applyReadStatus() }
        }
    }
    public private(set) var selectedServerId: UUID?
    public private(set) var needsLogin: Set<UUID> = []

    private var startups: [UUID: ServerStartup] = [:]
    @ObservationIgnored private var loginAttempts: [UUID: UUID] = [:]
    @ObservationIgnored private var navigationSave: Task<Void, Never>?
    @ObservationIgnored var navigationDelay: Duration = .milliseconds(400)
    @ObservationIgnored let store: AppStateStoring
    @ObservationIgnored let imageCache: ImageDiskCache?
    @ObservationIgnored let credentials: CredentialStore
    @ObservationIgnored let transport: HTTPTransport?
    @ObservationIgnored let realtimeFactory: ((URL, String) -> RealtimeClient)?
    @ObservationIgnored public var onNotification: ((MentionNotification) -> Void)?
    @ObservationIgnored public var isAppActive: () -> Bool = { true }

    public init(
        store: AppStateStoring,
        credentials: CredentialStore,
        transport: HTTPTransport? = nil,
        realtimeFactory: ((URL, String) -> RealtimeClient)? = nil
    ) {
        self.store = store
        imageCache = (store as? UserStorage).map { ImageDiskCache(directory: $0.imageCacheDirectory) }
        self.credentials = credentials
        self.transport = transport
        self.realtimeFactory = realtimeFactory
        let state = store.load()
        servers = state.servers
        settings = state.settings
        selectedServerId = state.settings.lastServerId.flatMap { id in state.servers.contains { $0.id == id } ? id : nil } ?? state.servers.first?.id
    }

    public var selectedServer: ServerConfig? { servers.first { $0.id == selectedServerId } }

    public var selectedSession: ServerSession? { selectedServerId.flatMap { sessions[$0] } }

    public func session(for serverId: UUID) -> ServerSession? { sessions[serverId] }

    public func unread(serverId: UUID) -> ChannelUnread {
        sessions[serverId]?.totalUnread ?? .none
    }

    public var totalMentions: Int {
        servers.reduce(0) { $0 + unread(serverId: $1.id).mentions }
    }

    public var hasUnread: Bool {
        servers.contains { unread(serverId: $0.id).unread }
    }

    public var badgeLabel: String? {
        guard settings.showUnreadBadge else { return nil }
        let mentions = totalMentions
        if mentions > 0 { return mentions > 99 ? "99+" : String(mentions) }
        return hasUnread ? "•" : nil
    }

    public func isReadingCredentials(for serverId: UUID) -> Bool {
        startups[serverId] != nil && sessions[serverId]?.client.token == nil && !needsLogin.contains(serverId)
    }

    public func startAll() async {
        await withTaskGroup(of: Void.self) { group in
            for server in servers where startups[server.id] == nil && loginAttempts[server.id] == nil && !needsLogin.contains(server.id) {
                let startup = ServerStartup()
                startups[server.id] = startup
                group.addTask { await self.start(server, startup: startup) }
            }
        }
    }

    private final class ServerStartup: Sendable {
        let tokens = AsyncStream<String?>.makeStream()
    }

    private func start(_ server: ServerConfig, startup: ServerStartup) async {
        let id = server.id
        defer { if startups[id] === startup { startups[id] = nil } }
        guard !Task.isCancelled, startups[id] === startup else { return }
        let session: ServerSession
        if let existing = sessions[id], existing.client.token != nil {
            session = existing
        } else {
            let continuation = startup.tokens.continuation
            DispatchQueue.global(qos: .userInitiated).async { [credentials] in
                continuation.yield(credentials.token(for: id))
                continuation.finish()
            }
            var iterator = startup.tokens.stream.makeAsyncIterator()
            guard let token = await iterator.next(), !Task.isCancelled, startups[id] === startup,
                  let current = servers.first(where: { $0.id == id && $0.url == server.url }) else { return }
            sessions[id] = nil
            session = makeSession(for: current, token: token)
        }
        await session.start()
        guard !Task.isCancelled, startups[id] === startup, sessions[id] === session else { return }
        await restoreSelectionIfSelected(serverId: id)
    }

    private func cancelStartup(_ serverId: UUID) {
        startups.removeValue(forKey: serverId)?.tokens.continuation.finish()
    }

    func restoreSelectionIfSelected(serverId: UUID) async {
        guard selectedServerId == serverId else { return }
        await restoreSelection(serverId: serverId)
    }

    public func stopAll() {
        flushNavigation()
        for startup in startups.values { startup.tokens.continuation.finish() }
        startups.removeAll()
        loginAttempts.removeAll()
        for session in sessions.values {
            session.stop()
            session.updateToken(nil)
        }
    }

    @discardableResult
    func makeSession(for server: ServerConfig, token: String?) -> ServerSession {
        if let existing = sessions[server.id] { return existing }
        let session = ServerSession(serverId: server.id, client: APIClient(baseURL: server.url, token: token, transport: transport), realtimeFactory: realtimeFactory)
        if let storage = store as? UserStorage {
            session.imageCache = imageCache
            do {
                session.drafts = try TextDrafts(storage: storage, server: server) { [weak session] in
                    session?.lastError = "Could not save local drafts."
                }
            } catch {
                session.lastError = "Could not open local drafts."
            }
        }
        session.isAppActive = { [weak self] in
            guard let self else { return false }
            return self.isAppActive() && self.selectedServerId == server.id
        }
        session.onNotification = { [weak self] in self?.onNotification?($0) }
        session.onUnauthorized = { [weak self, weak session] in
            guard let self, let session, self.sessions[server.id] === session else { return }
            self.clearImages(serverId: server.id)
            self.needsLogin.insert(server.id)
        }
        session.onSelectionChange = { [weak self] teamId, channelId in
            self?.rememberSelection(serverId: server.id, teamId: teamId, channelId: channelId)
        }
        session.collapsedThreads = settings.collapsedThreads
        session.readStatusEnabled = settings.showReadStatus
        session.teamLayout = server.teamLayout
        session.onTeamLayoutChange = { [weak self] layout in
            self?.rememberTeamLayout(serverId: server.id, layout: layout)
        }
        if token == nil { needsLogin.insert(server.id) }
        sessions[server.id] = session
        return session
    }

    func restoreSelection(serverId: UUID) async {
        guard let session = sessions[serverId], session.connection == .connected || session.connection == .reconnecting,
              session.currentTeamId == nil,
              let server = servers.first(where: { $0.id == serverId })
        else { return }
        let teamId = server.lastTeamId.flatMap { id in session.teams.contains { $0.id == id } ? id : nil } ?? session.orderedTeams.first?.id
        guard let teamId else { return }
        await session.restoreTeam(teamId, channelId: server.lastChannelByTeam[teamId])
    }

    func rememberSelection(serverId: UUID, teamId: String?, channelId: String?) {
        guard let index = servers.firstIndex(where: { $0.id == serverId }) else { return }
        let channelChanged = teamId.map { channelId != nil && servers[index].lastChannelByTeam[$0] != channelId } ?? false
        guard servers[index].lastTeamId != teamId || channelChanged else { return }
        servers[index].lastTeamId = teamId
        if let teamId, let channelId { servers[index].lastChannelByTeam[teamId] = channelId }
        scheduleNavigationSave()
    }

    private func scheduleNavigationSave() {
        guard store is UserStorage else { return persist() }
        navigationSave?.cancel()
        navigationSave = Task { [weak self, navigationDelay] in
            do { try await Task.sleep(for: navigationDelay) } catch { return }
            self?.flushNavigation()
        }
    }

    private func flushNavigation() {
        guard let navigationSave, let storage = store as? UserStorage else { return }
        navigationSave.cancel()
        self.navigationSave = nil
        try? storage.saveNavigation(AppState(servers: servers, settings: settings))
    }

    func rememberTeamLayout(serverId: UUID, layout: TeamLayout) {
        guard let index = servers.firstIndex(where: { $0.id == serverId }), servers[index].teamLayout != layout else { return }
        servers[index].teamLayout = layout
        persist()
    }

    func applyCollapsedThreads() {
        let enabled = settings.collapsedThreads
        for session in sessions.values {
            Task { await session.setCollapsedThreads(enabled) }
        }
    }

    func applyReadStatus() {
        let enabled = settings.showReadStatus
        for session in sessions.values {
            Task { await session.setReadStatusEnabled(enabled) }
        }
    }

    public func select(serverId: UUID) async {
        guard servers.contains(where: { $0.id == serverId }) else { return }
        selectedServerId = serverId
        settings.lastServerId = serverId
        for (id, session) in sessions where id != serverId { session.stopReadStatusPolling() }
        await restoreSelection(serverId: serverId)
        await markSelectedChannelViewed()
        await refreshSelectedPresence()
        await refreshSelectedReadStatus()
    }

    public func markSelectedChannelViewed() async {
        guard isAppActive(), let session = selectedSession, session.connection == .connected else { return }
        await session.markCurrentChannelViewedIfUnread()
    }

    public func refreshSelectedPresence() async {
        guard let session = selectedSession, session.connection == .connected else { return }
        await session.refreshPresence()
    }

    public func refreshSelectedReadStatus() async {
        guard let session = selectedSession, session.connection == .connected else { return }
        await session.refreshVisibleReadStatus(restartPolling: true)
    }

    public func appDidResignActive() {
        flushNavigation()
        for session in sessions.values {
            session.drafts?.flush()
            session.stopReadStatusPolling()
        }
    }

    public func selectServer(at index: Int) async {
        guard servers.indices.contains(index) else { return }
        await select(serverId: servers[index].id)
    }

    public func validate(url raw: String) async throws -> (URL, ClientConfig) {
        let url = try APIClient.normalize(raw)
        let client = APIClient(baseURL: url, transport: transport)
        do {
            _ = try await client.ping()
            return (url, try await client.clientConfig())
        } catch let error as APIError {
            if case .invalidURL = error { throw error }
            if url.scheme == "https", !raw.contains("://"), let fallback = URL(string: url.absoluteString.replacingOccurrences(of: "https://", with: "http://")) {
                let insecure = APIClient(baseURL: fallback, transport: transport)
                if (try? await insecure.ping()) == true {
                    return (fallback, try await insecure.clientConfig())
                }
            }
            throw error
        }
    }

    @discardableResult
    public func addServer(name: String, url: URL) -> ServerConfig {
        if let existing = servers.first(where: { $0.url == url }) { return existing }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let server = ServerConfig(name: trimmed.isEmpty ? (url.host() ?? url.absoluteString) : trimmed, url: url)
        servers.append(server)
        needsLogin.insert(server.id)
        if selectedServerId == nil { selectedServerId = server.id }
        persist()
        return server
    }

    public func updateServer(_ server: ServerConfig) {
        guard let index = servers.firstIndex(where: { $0.id == server.id }) else { return }
        if servers[index].url == server.url {
            servers[index].name = server.name
        } else {
            clearImages(serverId: server.id)
            discardDrafts(serverId: server.id)
            cancelStartup(server.id)
            loginAttempts[server.id] = nil
            sessions[server.id]?.stop()
            sessions[server.id] = nil
            credentials.removeToken(for: server.id)
            needsLogin.remove(server.id)
            let replacement = ServerConfig(name: server.name, url: server.url)
            servers[index] = replacement
            needsLogin.insert(replacement.id)
            if selectedServerId == server.id { selectedServerId = replacement.id }
            if settings.lastServerId == server.id { settings.lastServerId = replacement.id }
        }
        persist()
    }

    @discardableResult
    private func clearImages(serverId: UUID) -> Task<Void, Never>? {
        guard let imageCache else { return nil }
        let session = sessions[serverId]?.client.cacheID
        return Task { await imageCache.clear(serverId: serverId, session: session) }
    }

    private func discardDrafts(serverId: UUID) {
        sessions[serverId]?.drafts?.discard()
        sessions[serverId]?.drafts = nil
        try? (store as? UserStorage)?.removeDrafts(serverId: serverId)
    }

    public func removeServer(_ serverId: UUID) async {
        let clearing = clearImages(serverId: serverId)
        discardDrafts(serverId: serverId)
        cancelStartup(serverId)
        loginAttempts[serverId] = nil
        if let session = sessions[serverId] {
            session.stop()
            let client = session.client
            Task.detached { try? await client.logout() }
        }
        sessions[serverId] = nil
        credentials.removeToken(for: serverId)
        servers.removeAll { $0.id == serverId }
        needsLogin.remove(serverId)
        if selectedServerId == serverId { selectedServerId = servers.first?.id }
        settings.lastServerId = selectedServerId
        persist()
        await clearing?.value
    }

    public func moveServers(fromOffsets source: IndexSet, toOffset destination: Int) {
        let moving = source.sorted().map { servers[$0] }
        var remaining = servers.enumerated().filter { !source.contains($0.offset) }.map(\.element)
        let insertAt = destination - source.filter { $0 < destination }.count
        remaining.insert(contentsOf: moving, at: max(0, min(insertAt, remaining.count)))
        servers = remaining
        persist()
    }

    public func login(serverId: UUID, loginId: String, password: String, mfaToken: String? = nil) async throws {
        try await login(serverId: serverId) { client in
            try await client.login(loginId: loginId, password: password, mfaToken: mfaToken).token
        }
    }

    public func login(serverId: UUID, accessToken: String) async throws {
        try await login(serverId: serverId) { client in
            var client = client
            let token = accessToken.trimmingCharacters(in: .whitespacesAndNewlines)
            client.token = token
            _ = try await client.me()
            return token
        }
    }

    private func login(serverId: UUID, authenticate: @MainActor (APIClient) async throws -> String) async throws {
        guard let server = servers.first(where: { $0.id == serverId }) else { return }
        cancelStartup(serverId)
        let attempt = UUID()
        loginAttempts[serverId] = attempt
        defer {
            if loginAttempts[serverId] == attempt {
                loginAttempts[serverId] = nil
                if sessions[serverId] == nil { needsLogin.insert(serverId) }
            }
        }
        let token = try await authenticate(APIClient(baseURL: server.url, transport: transport))
        try Task.checkCancellation()
        guard loginAttempts[serverId] == attempt else { throw CancellationError() }
        try credentials.setToken(token, for: serverId)
        sessions[serverId]?.stop()
        sessions[serverId] = nil
        needsLogin.remove(serverId)
        let session = makeSession(for: server, token: token)
        await session.start()
        guard loginAttempts[serverId] == attempt, sessions[serverId] === session else { throw CancellationError() }
        if selectedServerId == serverId { await restoreSelection(serverId: serverId) }
    }

    public func logout(serverId: UUID) async {
        let clearing = clearImages(serverId: serverId)
        discardDrafts(serverId: serverId)
        cancelStartup(serverId)
        loginAttempts[serverId] = nil
        let session = sessions.removeValue(forKey: serverId)
        session?.stop()
        credentials.removeToken(for: serverId)
        needsLogin.insert(serverId)
        try? await session?.client.logout()
        await clearing?.value
    }

    func persist() {
        navigationSave?.cancel()
        navigationSave = nil
        try? store.save(AppState(servers: servers, settings: settings))
    }
}
