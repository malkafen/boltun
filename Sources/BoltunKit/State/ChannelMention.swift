import Foundation

public enum ChannelMention {
    public static let keys = ["@all", "@channel", "@here"]

    public static func isPresent(in message: String) -> Bool {
        keys.contains { matches(message, key: $0) }
    }

    public static func userKeys(_ user: User) -> [String] {
        (["@" + user.username] + keywords(user)).filter { !$0.isEmpty && $0 != "@" }
    }

    public static func keywords(_ user: User) -> [String] {
        var result = (user.notifyProps[AccountNotifyKey.mentionKeys] ?? "")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
        if user.notifyProps[AccountNotifyKey.firstName] == "true" { result.append(user.firstName) }
        return result.filter { !$0.isEmpty && $0 != "@" }
    }

    public static func mentionsUser(_ message: String, user: User) -> Bool {
        if !user.username.isEmpty && matches(message, key: "@" + user.username) { return true }
        if user.notifyProps[AccountNotifyKey.firstName] == "true" && matches(message, key: user.firstName, caseSensitive: true) { return true }
        let keys = AccountNotifySettings.parseKeywords(user.notifyProps[AccountNotifyKey.mentionKeys] ?? "")
        return keys.contains { $0 != "@" && matches(message, key: $0) }
    }

    public static func isChannelWideOnly(message: String, user: User) -> Bool {
        isPresent(in: message) && !mentionsUser(message, user: user)
    }

    static func matches(_ message: String, key: String, caseSensitive: Bool = false) -> Bool {
        guard !key.isEmpty, !message.isEmpty else { return false }
        let pattern = "(?<![\\w@])\(NSRegularExpression.escapedPattern(for: key))\\b"
        return message.range(of: pattern, options: caseSensitive ? .regularExpression : [.regularExpression, .caseInsensitive]) != nil
    }
}
