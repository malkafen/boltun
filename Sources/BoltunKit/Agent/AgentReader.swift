import Foundation

public enum AgentMode: String, CaseIterable, Sendable {
    case newMessages = "New messages only"
    case triggered = "Triggered messages only"
    case history = "Channel history"
}

@MainActor
public final class AgentReader {
    let session: ServerSession
    let channels: Set<String>
    let mode: AgentMode
    let serverName: String
    private let keywords: [String]
    private let mentions: Bool
    private let started: Int64
    private let account: String
    private let types: [String: ChannelType]
    private var sharedThreads: [String: String] = [:]
    private var sequence = 0
    private var droppedThrough = 0
    private var buffer: [(cursor: Int, post: Post)] = []
    private var waiters: [UUID: AsyncStream<Void>.Continuation] = [:]
    public var onRevoke: (() -> Void)?

    public init?(
        session: ServerSession, serverName: String, channels: Set<String>, mode: AgentMode,
        keywords: [String] = [], mentions: Bool = false
    ) {
        self.session = session
        self.serverName = serverName
        self.channels = channels
        self.mode = mode
        self.mentions = mentions
        self.keywords = keywords.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        started = session.now().mattermostMillis
        account = session.myId
        types = session.channels.filter { channels.contains($0.key) }.mapValues(\.type)
        guard session.agentReader == nil, !channels.isEmpty, !account.isEmpty, validScope,
              mode != .triggered || mentions || !self.keywords.isEmpty else { return nil }
        session.agentReader = self
    }

    private var validScope: Bool {
        session.connection == .connected && session.myId == account && session.client.token?.isEmpty == false &&
        channels.allSatisfy { id in
            guard let channel = session.channels[id] else { return false }
            return !channel.isArchived && channel.type == types[id] && session.members[id]?.userId == account
        }
    }

    public var active: Bool { session.agentReader === self && validScope }

    func revalidate() {
        if !validScope { revoke() }
    }

    public func revoke() {
        guard session.agentReader === self else { return }
        session.agentReader = nil
        buffer.removeAll()
        wake()
        onRevoke?()
    }

    private func wake() {
        for waiter in waiters.values { waiter.finish() }
        waiters.removeAll()
    }

    private func eligible(_ post: Post) -> Bool {
        channels.contains(post.channelId) && !post.isDeleted && !post.isBurnOnRead && !post.isSystemMessage &&
        !session.deletedPostIds.contains(post.id) && !session.deletedPostIds.contains(post.rootId) && !post.message.isEmpty
    }

    private func mentionsMe(_ post: Post) -> Bool {
        guard let username = session.me?.username, !username.isEmpty else { return false }
        let name = NSRegularExpression.escapedPattern(for: username)
        let pattern = "(?<![\\w@])@\(name)(?![\\w-]|\\.[\\w-])"
        return post.message.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    func receive(_ post: Post) {
        guard mode != .history, post.createAt > started, eligible(post), active,
              !buffer.contains(where: { $0.post.id == post.id }) else { return }
        if mode == .triggered {
            guard mentions && mentionsMe(post) || keywords.contains(where: {
                post.message.range(of: $0, options: .caseInsensitive) != nil
            }) else { return }
        }
        sequence += 1
        buffer.append((sequence, post))
        if buffer.count > 200 { droppedThrough = buffer.removeFirst().cursor }
        wake()
    }

    func remove(_ id: String, includingReplies: Bool = true) {
        buffer.removeAll { $0.post.id == id || (includingReplies && $0.post.rootId == id) }
        if includingReplies { sharedThreads[id] = nil }
    }

    private func wait() async {
        let id = UUID()
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        waiters[id] = continuation
        let timeout = Task {
            try await Task.sleep(for: .seconds(20))
            continuation.finish()
        }
        defer {
            timeout.cancel()
            waiters[id] = nil
        }
        for await _ in stream { break }
    }

    private func message(_ post: Post) -> JSONValue {
        .object([
            "id": .string(post.id), "channel_id": .string(post.channelId), "thread_id": .string(post.threadId),
            "author": .string(session.users[post.userId]?.username ?? post.userId),
            "created_ms": .number(Double(post.createAt)), "text": .string(post.message)
        ])
    }

    func read(_ tool: AgentTool, arguments: JSONObject) async throws -> JSONObject {
        guard active, tool.available(in: mode), tool.accepts(arguments) else { throw AgentToolError.invalid }
        switch tool {
        case .servers:
            return ["servers": .array([.string(serverName)])]
        case .channels:
            let list = channels.sorted().compactMap { session.channels[$0] }.map { channel in
                JSONValue.object([
                    "id": .string(channel.id), "name": .string(session.displayName(channel: channel)),
                    "team": .string(session.teams.first { $0.id == channel.teamId }?.displayName ?? "")
                ])
            }
            return ["channels": .array(list)]
        case .newMessages, .wait:
            let cursor = arguments["cursor"]?.intValue ?? 0
            guard cursor <= sequence else { throw AgentToolError.invalid }
            if tool == .wait && !buffer.contains(where: { $0.cursor > cursor }) { await wait() }
            guard active, !Task.isCancelled else { throw AgentToolError.invalid }
            let page = buffer.filter { $0.cursor > cursor }.prefix(30)
            return [
                "messages": .array(page.map { message($0.post) }),
                "cursor": .number(Double(page.last?.cursor ?? sequence)), "gap": .bool(cursor < droppedThrough)
            ]
        default:
            guard let id = arguments["channel_id"]?.stringValue, channels.contains(id) else { throw AgentToolError.invalid }
            return try await history(tool, channelId: id, arguments: arguments)
        }
    }

    private func history(_ tool: AgentTool, channelId: String, arguments: JSONObject) async throws -> JSONObject {
        let count = 50
        let page: [Post]
        if tool == .thread {
            guard let root = arguments["thread_id"]?.stringValue, sharedThreads[root] == channelId else {
                throw AgentToolError.invalid
            }
            let list = try await session.client.postThread(postId: root)
            let posts = list.posts.values.filter { $0.channelId == channelId && $0.threadId == root && eligible($0) }
                .sorted { ($0.createAt, $0.id) < ($1.createAt, $1.id) }
            let offset = arguments["offset"]?.intValue ?? 0
            page = Array(posts.dropFirst(offset).prefix(count))
        } else {
            let request = arguments["before"]?.stringValue.map { PostPage.before(postId: $0, perPage: count) } ?? .latest(perPage: count)
            page = try await session.client.posts(channelId: channelId, page: request).orderedPosts
        }
        guard active, !Task.isCancelled else { throw AgentToolError.invalid }
        let matches = page.filter { post in
            guard post.channelId == channelId, eligible(post) else { return false }
            switch tool {
            case .search:
                guard let term = arguments["query"]?.stringValue else { return false }
                return post.message.range(of: term, options: .caseInsensitive) != nil
            case .mentions: return mentionsMe(post)
            case .unread: return post.createAt > (session.members[channelId]?.lastViewedAt ?? 0) && post.userId != account
            default: return true
            }
        }
        if sharedThreads.count + matches.count > 2_000 { sharedThreads.removeAll(keepingCapacity: true) }
        for post in matches { sharedThreads[post.threadId] = channelId }
        var result: JSONObject = ["messages": .array(matches.map(message))]
        if page.count == count, let last = page.last {
            if tool == .thread {
                result["next_offset"] = .number(Double((arguments["offset"]?.intValue ?? 0) + count))
            } else if last.channelId == channelId {
                result["before"] = .string(last.id)
            }
        }
        return result
    }
}
