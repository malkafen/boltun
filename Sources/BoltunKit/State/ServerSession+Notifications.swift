import Foundation

extension ServerSession {
    public func notifySettings(channelId: String) -> ChannelNotifySettings {
        ChannelNotifySettings(member: members[channelId], user: me)
    }

    public func isMuted(channelId: String) -> Bool {
        members[channelId]?.isMuted ?? false
    }

    @discardableResult
    public func setMuted(channelId: String, _ muted: Bool) async -> Bool {
        guard isMuted(channelId: channelId) != muted else { return true }
        return await updateNotifyProps(channelId: channelId, ChannelNotifySettings.muteProps(muted))
    }

    @discardableResult
    public func toggleMuted(channelId: String) async -> Bool {
        await setMuted(channelId: channelId, !isMuted(channelId: channelId))
    }

    @discardableResult
    public func applyNotifySettings(_ settings: ChannelNotifySettings, channelId: String) async -> Bool {
        let props = settings.changes(from: notifySettings(channelId: channelId))
        guard !props.isEmpty else { return true }
        return await updateNotifyProps(channelId: channelId, props)
    }

    @discardableResult
    public func updateNotifyProps(channelId: String, _ props: [String: String]) async -> Bool {
        guard !props.isEmpty, !myId.isEmpty, let previous = members[channelId] else { return false }
        var updated = previous
        updated.notifyProps.merge(props) { _, new in new }
        guard updated != previous else { return true }
        members[channelId] = updated
        do {
            try await client.updateChannelNotifyProps(channelId: channelId, userId: myId, props: props)
            return true
        } catch {
            if members[channelId]?.notifyProps == updated.notifyProps {
                members[channelId]?.notifyProps = previous.notifyProps
            }
            report(error)
            return false
        }
    }

    public var accountNotifySettings: AccountNotifySettings? {
        me.map(AccountNotifySettings.init(user:))
    }

    @discardableResult
    public func applyAccountNotifySettings(_ settings: AccountNotifySettings) async -> Bool {
        guard let previous = me else { return false }
        guard settings != AccountNotifySettings(user: previous) else { return true }
        let props = settings.notifyProps(for: previous)
        replaceMyNotifyProps(props)
        do {
            let saved = try await client.updateMyNotifyProps(props)
            if me?.notifyProps == props, saved.id == myId {
                me = saved
                users[saved.id] = saved
            }
            return true
        } catch {
            if me?.notifyProps == props { replaceMyNotifyProps(previous.notifyProps) }
            report(error)
            return false
        }
    }

    func replaceMyNotifyProps(_ props: [String: String]) {
        me?.notifyProps = props
        if !myId.isEmpty { users[myId]?.notifyProps = props }
    }

    public func isMuted(teamId: String) -> Bool {
        teamLayout.isMuted(teamId)
    }

    public func setMuted(teamId: String, _ muted: Bool) {
        guard isMuted(teamId: teamId) != muted else { return }
        teamLayout.setMuted(teamId, muted, in: teams)
    }

    public func toggleMuted(teamId: String) {
        setMuted(teamId: teamId, !isMuted(teamId: teamId))
    }

    public func isQuiet(channelId: String) -> Bool {
        if isMuted(channelId: channelId) { return true }
        guard let channel = channels[channelId] else { return false }
        return notificationsSuppressed(teamId: channel.teamId, channelType: channel.type)
    }

    func notificationsSuppressed(teamId: String, channelType: ChannelType) -> Bool {
        !channelType.isDirectOrGroup && !teamId.isEmpty && isMuted(teamId: teamId)
    }
}
