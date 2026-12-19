import Foundation

public struct MentionNotification: Hashable, Sendable {
    public var serverId: UUID
    public var teamId: String
    public var channelId: String
    public var postId: String
    public var rootId: String
    public var title: String
    public var body: String

    public init(serverId: UUID, teamId: String, channelId: String, postId: String, rootId: String, title: String, body: String) {
        self.serverId = serverId
        self.teamId = teamId
        self.channelId = channelId
        self.postId = postId
        self.rootId = rootId
        self.title = title
        self.body = body
    }
}

public enum NotificationPolicy {
    public static func shouldNotify(
        post: Post,
        channelType: ChannelType,
        mentioned: Bool,
        me: User,
        member: ChannelMember?,
        myStatus: UserStatusValue?,
        isViewingChannel: Bool,
        isChannelWideMention: Bool = false,
        isTeamMuted: Bool = false,
        isMembershipUnknown: Bool = false,
        isThreadReply: Bool = false,
        isFollowingThread: Bool = true
    ) -> Bool {
        guard post.userId != me.id || post.isFromWebhook, !post.isSystemMessage, !post.isDeleted, !post.isSilentNotification else { return false }
        if myStatus == .dnd || myStatus == .outOfOffice || isViewingChannel || isTeamMuted || isMembershipUnknown { return false }
        let settings = ChannelNotifySettings(member: member, user: me)
        guard !settings.muted else { return false }
        let level = settings.desktopLevel(user: me)
        guard level != .none else { return false }
        if channelType == .group && settings.desktop == .mention {
            return explicitlyMentionsUser(post, me: me, settings: settings)
        }
        let counts = mentioned && !(isChannelWideMention && settings.ignoresChannelMentions(user: me))
        if isThreadReply {
            guard isFollowingThread else { return false }
            return counts || level == .all || settings.desktopThreadsLevel(user: me) == .all
        }
        return counts || level == .all || channelType.isDirectOrGroup
    }

    private static func explicitlyMentionsUser(_ post: Post, me: User, settings: ChannelNotifySettings) -> Bool {
        var parts = [post.message]
        for attachment in post.attachments {
            guard let fields = attachment.objectValue else { continue }
            parts += ["pretext", "title", "text", "footer"].compactMap { fields[$0]?.stringValue }
            for item in fields["fields"]?.arrayValue ?? [] {
                parts += ["title", "value"].compactMap { item.objectValue?[$0]?.stringValue }
            }
        }
        let text = parts.joined(separator: "\n")
        return ChannelMention.mentionsUser(text, user: me)
            || (!settings.ignoresChannelMentions(user: me) && ChannelMention.isPresent(in: text))
    }

    public static func soundEnabled(member: ChannelMember?, user: User?) -> Bool {
        switch member?.notifyProps["desktop_sound"] {
        case "on": return true
        case "off": return false
        default: return user?.notifyProps["desktop_sound"] != "false"
        }
    }

    public static func preview(_ message: String, limit: Int = 200) -> String {
        let collapsed = message
            .replacingOccurrences(of: "\r", with: "")
            .split(separator: "\n", omittingEmptySubsequences: true)
            .joined(separator: " ")
        if collapsed.count <= limit { return collapsed }
        return String(collapsed.prefix(limit - 1)) + "…"
    }
}
