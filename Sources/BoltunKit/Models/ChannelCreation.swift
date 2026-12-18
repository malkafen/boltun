import Foundation

public struct ChannelCreation: Sendable {
    public let teamId: String
    public let displayName: String
    public let name: String
    public let purpose: String
    public let type: ChannelType

    public init(teamId: String, displayName: String, name: String, purpose: String, isPrivate: Bool) {
        self.teamId = teamId
        self.displayName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.purpose = purpose.trimmingCharacters(in: .whitespacesAndNewlines)
        type = isPrivate ? .private : .open
    }

    public var validationError: String? {
        if teamId.isEmpty { return "Select a team." }
        if displayName.isEmpty { return "Enter a channel name." }
        if displayName.unicodeScalars.count > 64 { return "Channel names can contain up to 64 characters." }
        if name.isEmpty { return "Enter a channel URL." }
        if name.utf8.count > 64 { return "Channel URLs can contain up to 64 characters." }
        if name.range(of: #"^[a-z0-9][a-z0-9_-]*$"#, options: .regularExpression) == nil {
            return "Start the URL with a letter or number. Use a-z, 0-9, hyphens and underscores."
        }
        if name.range(of: #"^(?:[0-9a-f]{40}|[a-z0-9]{26}__[a-z0-9]{26})$"#, options: .regularExpression) != nil {
            return "This URL is reserved for direct messages."
        }
        if purpose.unicodeScalars.count > 250 { return "Channel purposes can contain up to 250 characters." }
        return nil
    }

    public static func suggestedName(for title: String) -> String {
        let latin = title.applyingTransform(.toLatin, reverse: false) ?? title
        let ascii = latin.folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil).lowercased()
        let slug = ascii.replacingOccurrences(of: "[^a-z0-9_-]+", with: "-", options: .regularExpression)
        let separators = CharacterSet(charactersIn: "-_")
        return String(slug.trimmingCharacters(in: separators).prefix(64)).trimmingCharacters(in: separators)
    }
}
