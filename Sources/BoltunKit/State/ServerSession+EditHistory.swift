import Foundation

public struct MessageVersion: Identifiable, Equatable, Sendable {
    public let id: String
    public let timestamp: Int64
    public let message: String
    public let filenames: [String]
    public let isOriginal: Bool

    init(_ post: Post) {
        id = post.id
        timestamp = post.isEdited ? post.editAt : post.createAt
        message = post.message
        filenames = post.metadata.files.map(\.name).filter { !$0.isEmpty }
        isOriginal = !post.isEdited
    }
}

public enum EditHistory: Equatable, Sendable {
    case versions([MessageVersion])
    case forbidden
    case unavailable
    case failed
}

private struct EditHistoryRecord: Decodable {
    let originalId: String
    let post: Post

    enum CodingKeys: String, CodingKey {
        case originalId = "original_id"
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        originalId = try fields.decode(String.self, forKey: .originalId)
        post = try Post(from: decoder)
    }
}

extension ServerSession {
    public func canViewEditHistory(of post: Post) -> Bool {
        !myId.isEmpty && post.userId == myId && members[post.channelId]?.userId == myId &&
            !post.id.isEmpty && post.isEdited && !post.isDeleted && !post.isSystemMessage && !post.isBurnOnRead &&
            !isPending(postId: post.id) && post.pendingPostId != post.id &&
            !deletedPostIds.contains(post.id) && !deletedPostIds.contains(post.rootId)
    }

    public func editHistory(postId: String) async -> EditHistory {
        guard let current = posts[postId], canViewEditHistory(of: current) else { return .unavailable }
        let account = client.cacheID
        let generation = lifecycleGeneration
        func isCurrent() -> Bool {
            guard !Task.isCancelled, generation == lifecycleGeneration, client.cacheID == account,
                  let latest = posts[postId], latest.channelId == current.channelId,
                  latest.editAt == current.editAt, latest.rootId == current.rootId else { return false }
            return canViewEditHistory(of: latest)
        }
        do {
            let records = try await client.send([EditHistoryRecord].self, .get, "posts/\(postId)/edit_history")
            guard isCurrent() else { return .unavailable }
            var seen: Set<String> = [postId]
            var versions = [MessageVersion(current)]
            var previous = current
            for record in records.sorted(by: { $0.post.editAt > $1.post.editAt }) {
                let post = record.post
                guard record.originalId == postId, post.channelId == current.channelId,
                      post.userId == current.userId, post.rootId == current.rootId,
                      !post.isSystemMessage, !post.isBurnOnRead, !post.id.isEmpty,
                      seen.insert(post.id).inserted else { continue }
                if post.editAt == previous.editAt && post.message == previous.message && post.fileIds == previous.fileIds { continue }
                versions.append(MessageVersion(post))
                previous = post
            }
            return versions.count > 1 ? .versions(versions) : .unavailable
        } catch {
            guard isCurrent() else { return .unavailable }
            let failure = APIError.wrap(error)
            report(failure, silently: true)
            switch failure {
            case .unauthorized, .server(status: 403, body: _): return .forbidden
            case .server(status: 404, body: _), .server(status: 405, body: _), .server(status: 501, body: _): return .unavailable
            default: return .failed
            }
        }
    }
}
