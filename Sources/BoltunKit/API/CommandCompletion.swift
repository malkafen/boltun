import Foundation

public struct CommandCompletion: Decodable, Sendable {
    public let trigger: String
    public let hint: String?
    public let description: String?

    enum CodingKeys: String, CodingKey {
        case trigger = "Complete"
        case hint = "Hint"
        case description = "Description"
    }
}

extension APIClient {
    public func commandCompletions(teamId: String, channelId: String, rootId: String) async throws -> [CommandCompletion] {
        try await send([CommandCompletion].self, .get, "teams/\(teamId)/commands/autocomplete_suggestions",
                       query: ["user_input": "/", "channel_id": channelId, "root_id": rootId])
    }
}
