import Foundation

extension APIClient {
    func executeCommand(_ command: String, channelId: String, teamId: String, rootId: String) async throws -> JSONObject {
        let body = ["command": command, "channel_id": channelId, "team_id": teamId, "root_id": rootId]
        let (data, _) = try await perform(request(.post, "commands/execute", body: try encode(body)))
        return (try? MattermostJSON.decoder.decode(JSONObject.self, from: data)) ?? [:]
    }
}

extension ServerSession {
    public func executeCommand(_ command: String, channelId: String, teamId: String, rootId: String) async -> Bool {
        let generation = lifecycleGeneration
        let account = client.cacheID
        guard !myId.isEmpty, members[channelId] != nil, !teamId.isEmpty else {
            lastError = "Select a team and channel to run this command."
            return false
        }
        clearError()
        do {
            let response = try await client.executeCommand(command, channelId: channelId, teamId: teamId, rootId: rootId)
            let receivesEvents = await realtime?.isEstablished == true
            guard generation == lifecycleGeneration, account == client.cacheID, members[channelId] != nil else { return true }
            if !receivesEvents {
                for item in [response] + (response["extra_responses"]?.arrayValue?.compactMap(\.objectValue) ?? []) {
                    receiveCommandResponse(item, channelId: channelId, rootId: rootId)
                }
            }
            return true
        } catch {
            guard generation == lifecycleGeneration, account == client.cacheID else { return false }
            report(error)
            return false
        }
    }

    private func receiveCommandResponse(_ response: JSONObject, channelId: String, rootId: String) {
        let kind = response["response_type"]?.stringValue ?? ""
        guard kind.isEmpty || kind == "ephemeral" else { return }
        let target = response["channel_id"]?.stringValue?.nonEmpty ?? channelId
        let text = response["text"]?.stringValue ?? ""
        let attachments = response["attachments"]?.arrayValue ?? []
        guard members[target] != nil, !text.isEmpty || !attachments.isEmpty else { return }
        let post = Post(id: UUID().uuidString, userId: myId, channelId: target, rootId: rootId, message: text,
                        type: PostType.ephemeral, props: ["attachments": .array(attachments)])
        storeEphemeral(post)
    }

    func receiveEphemeral(_ event: WebSocketEvent) {
        guard event.broadcast.userId.isEmpty || event.broadcast.userId == myId,
              let post = event.embedded(Post.self, "post"), !post.id.isEmpty,
              members[post.channelId] != nil else { return }
        if post.props["type"]?.stringValue == "reminder", post.props["target_time"] != nil { return }
        storeEphemeral(post)
    }

    private func storeEphemeral(_ post: Post) {
        if let index = ephemeralPosts.firstIndex(where: { $0.id == post.id }) {
            guard ephemeralPosts[index].updateAt <= post.updateAt else { return }
            ephemeralPosts[index] = post
        } else {
            ephemeralPosts.append(post)
            if ephemeralPosts.count > 32 { ephemeralPosts.removeFirst() }
        }
    }

    public func dismissEphemeral(id: String) {
        ephemeralPosts.removeAll { $0.id == id }
    }
}
