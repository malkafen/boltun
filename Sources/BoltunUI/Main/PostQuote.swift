import BoltunKit
import Foundation

enum PostQuote {
    static func appending(_ message: String, to draft: String) -> String {
        let lines = message.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
            .map(trimEnd)
        guard let first = lines.firstIndex(where: { !$0.isEmpty }),
              let last = lines.lastIndex(where: { !$0.isEmpty }) else { return draft }
        let quote = lines[first...last].map { $0.isEmpty ? ">" : "> \($0)" }.joined(separator: "\n")
        let existing = trimEnd(draft)
        return (existing.isEmpty ? "" : existing + "\n\n") + quote + "\n\n"
    }

    private static func trimEnd(_ text: String) -> Substring {
        guard let last = text.lastIndex(where: { !$0.isWhitespace }) else { return "" }
        return text[...last]
    }
}

extension Workspace {
    func canQuote(_ post: Post, inThread: Bool) -> Bool {
        guard session.canSavePost(post), post.pendingPostId != post.id,
              post.message.contains(where: { !$0.isWhitespace }),
              let channel = session.channels[post.channelId], !channel.isArchived,
              session.members[post.channelId]?.userId == session.myId else { return false }
        if let partner = channel.directPartnerId(me: session.myId), session.users[partner]?.isDeactivated == true {
            return false
        }
        if inThread {
            guard threadRootId == post.threadId, let root = session.posts[post.threadId],
                  root.channelId == post.channelId, !root.isReply, !root.isDeleted, !root.isBurnOnRead else { return false }
        } else if session.currentChannelId != post.channelId {
            return false
        }
        return true
    }

    func quote(_ post: Post, inThread: Bool) {
        guard canQuote(post, inThread: inThread), let current = session.posts[post.id],
              current.message == post.message, current.userId == post.userId,
              current.channelId == post.channelId, current.rootId == post.rootId,
              canQuote(current, inThread: inThread) else { return }
        let state = composer(for: ComposerTarget(channelId: post.channelId, rootId: inThread ? post.threadId : ""))
        guard state.editingPostId == nil else {
            localError = "Finish editing before adding a quote."
            return
        }
        let draft = state.trimmedText
        guard !draft.hasPrefix("/") || draft.hasPrefix("//") else {
            localError = "Clear the slash command before adding a quote."
            return
        }
        state.replaceText(PostQuote.appending(post.message, to: state.text))
        state.requestFocus()
    }
}
