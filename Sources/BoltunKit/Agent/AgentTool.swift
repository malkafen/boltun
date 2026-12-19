import Foundation

enum AgentToolError: Error {
    case invalid
}

enum AgentTool: String, CaseIterable {
    case servers = "list_servers"
    case channels = "list_channels"
    case newMessages = "get_new_messages"
    case wait = "wait_for_messages"
    case messages = "get_messages"
    case search = "search_messages"
    case thread = "get_thread"
    case unread = "get_unread"
    case mentions = "get_mentions"

    func available(in mode: AgentMode) -> Bool {
        switch self {
        case .servers, .channels: true
        case .newMessages, .wait: mode != .history
        default: mode == .history
        }
    }

    private var description: String {
        switch self {
        case .servers: "Show the shared server."
        case .channels: "List shared channels with their channel_id (id) and team."
        case .newMessages: "Read up to 30 matching new messages. Pass the returned cursor next time. gap means some events expired."
        case .wait: "Wait up to 20 seconds for matching messages after cursor. Reuse the returned cursor, even on timeout."
        case .messages: "Read channel history, newest first."
        case .search: "Find a case-insensitive literal query in a channel history page."
        case .thread: "Use a thread_id returned by a recent history page in this channel. Read oldest first. Continue with offset set to next_offset."
        case .unread: "Read others' messages after the last channel view in a history page."
        case .mentions: "Find direct @username mentions of the signed-in user in a history page."
        }
    }

    private var fields: [String] {
        switch self {
        case .servers, .channels: []
        case .newMessages, .wait: ["cursor"]
        case .thread: ["channel_id", "thread_id", "offset"]
        case .search: ["channel_id", "query", "before"]
        default: ["channel_id", "before"]
        }
    }

    private var required: [String] { fields.filter { !["before", "cursor", "offset"].contains($0) } }

    var definition: JSONValue {
        var properties = JSONObject()
        for key in fields {
            properties[key] = ["cursor", "offset"].contains(key)
                ? .object(["type": .string("integer"), "minimum": .number(0)])
                : .object(["type": .string("string"), "minLength": .number(1)])
        }
        let paging = fields.contains("before") ? " Pass back before until absent, even on empty pages. Each page scans 50 posts." : ""
        return .object([
            "name": .string(rawValue), "description": .string(description + paging),
            "annotations": .object(["readOnlyHint": .bool(true)]),
            "inputSchema": .object([
                "type": .string("object"), "properties": .object(properties),
                "required": .array(required.map(JSONValue.string)), "additionalProperties": .bool(false)
            ])
        ])
    }

    func accepts(_ args: JSONObject) -> Bool {
        guard required.allSatisfy({ args[$0] != nil }) else { return false }
        return args.allSatisfy { key, value in
            guard fields.contains(key) else { return false }
            if key == "cursor" || key == "offset" {
                guard case .number(let n) = value else { return false }
                return n >= 0 && n <= 1_000_000_000 && n.rounded() == n
            }
            guard case .string(let text) = value, !text.isEmpty else { return false }
            if key == "query" { return text.utf8.count <= 256 }
            return text.utf8.count <= 64 && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
        }
    }
}
