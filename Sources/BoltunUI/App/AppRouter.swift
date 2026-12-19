import BoltunKit
import Foundation
import Observation
import SwiftUI

public enum AppSheet: Identifiable, Hashable, Sendable {
    case addServer
    case login(UUID)

    public var id: String {
        switch self {
        case .addServer: return "add-server"
        case .login(let id): return "login-\(id.uuidString)"
        }
    }
}

public enum AppCommand: Hashable, Sendable {
    case focusQuickSwitcher
    case focusSearch
    case focusComposer
    case toggleSidebar
    case toggleThreadPane
    case openThread(rootId: String)
    case highlightPost(postId: String)
}

public struct AppCommandEvent: Hashable, Sendable {
    public let sequence: Int
    public let command: AppCommand
}

@MainActor
@Observable
public final class AppRouter {
    public static let fontScaleRange: ClosedRange<Double> = 0.7...2.0
    public static let fontScaleStep = 0.1

    public let model: AppModel
    let agentAccess: AgentAccessSettings
    public var sheet: AppSheet?
    public var isSidebarVisible = true
    public var isThreadPaneVisible = false
    private var routeOwner: UUID?
    private var threadRootId: String?
    private var postId: String?
    public var pendingThreadRootId: String? { ownsRoute ? threadRootId : nil }
    public var pendingPostId: String? { ownsRoute ? postId : nil }

    private var ownsRoute: Bool {
        routeOwner != nil && routeOwner == model.selectedSession?.client.cacheID
    }

    public var settingsTab: SettingsTab = .general
    public private(set) var lastCommand: AppCommandEvent?
    public private(set) var lastRouteError: String?

    @ObservationIgnored public var showMainWindow: () -> Void = {}
    @ObservationIgnored public var openSettingsWindow: () -> Void = {}
    @ObservationIgnored public var openExternalURL: (URL) -> Void = { _ in }
    @ObservationIgnored public var connectionTimeout: Duration = .seconds(20)
    @ObservationIgnored let workspaces = WorkspaceRegistry()
    @ObservationIgnored private var sequence = 0

    public init(model: AppModel) {
        self.model = model
        agentAccess = AgentAccessSettings(model: model)
    }

    public func presentAddServer() {
        showMainWindow()
        sheet = .addServer
    }

    public func presentLogin(serverId: UUID) {
        guard model.servers.contains(where: { $0.id == serverId }) else { return }
        showMainWindow()
        sheet = .login(serverId)
    }

    public func dismissSheet() {
        sheet = nil
    }

    public func openSettings(tab: SettingsTab? = nil) {
        if let tab { settingsTab = tab }
        openSettingsWindow()
    }

    public func send(_ command: AppCommand) {
        sequence += 1
        lastCommand = AppCommandEvent(sequence: sequence, command: command)
        switch command {
        case .toggleSidebar:
            withAnimation(.easeInOut(duration: 0.2)) { isSidebarVisible.toggle() }
        case .toggleThreadPane:
            isThreadPaneVisible.toggle()
        case .openThread(let rootId):
            prepareRoute()
            threadRootId = rootId
            isThreadPaneVisible = true
        case .highlightPost(let postId):
            prepareRoute()
            self.postId = postId
        case .focusQuickSwitcher, .focusSearch, .focusComposer:
            break
        }
    }

    public func focusQuickSwitcher() { send(.focusQuickSwitcher) }
    public func focusSearch() { send(.focusSearch) }
    public func focusComposer() { send(.focusComposer) }
    public func toggleSidebar() { send(.toggleSidebar) }
    public func toggleThreadPane() { send(.toggleThreadPane) }

    private func prepareRoute() {
        guard !ownsRoute else { return }
        routeOwner = model.selectedSession?.client.cacheID
        threadRootId = nil
        postId = nil
    }

    public func consumePendingThreadRootId() -> String? {
        guard ownsRoute else { return nil }
        defer { threadRootId = nil }
        return threadRootId
    }

    public func consumePendingPostId() -> String? {
        guard ownsRoute else { return nil }
        defer { postId = nil }
        return postId
    }

    public var selectedIndex: Int? {
        model.servers.firstIndex { $0.id == model.selectedServerId }
    }

    public func selectServer(number: Int) async {
        await model.selectServer(at: number - 1)
    }

    public func selectNextServer() async {
        await cycleServer(by: 1)
    }

    public func selectPreviousServer() async {
        await cycleServer(by: -1)
    }

    func cycleServer(by offset: Int) async {
        let count = model.servers.count
        guard count > 1 else { return }
        let current = selectedIndex ?? 0
        await model.selectServer(at: ((current + offset) % count + count) % count)
    }

    public func zoomIn() { setFontScale(model.settings.fontScale + Self.fontScaleStep) }
    public func zoomOut() { setFontScale(model.settings.fontScale - Self.fontScaleStep) }
    public func resetZoom() { setFontScale(1.0) }

    public var canZoomIn: Bool { model.settings.fontScale < Self.fontScaleRange.upperBound - 0.001 }
    public var canZoomOut: Bool { model.settings.fontScale > Self.fontScaleRange.lowerBound + 0.001 }

    func setFontScale(_ value: Double) {
        let clamped = min(max((value * 10).rounded() / 10, Self.fontScaleRange.lowerBound), Self.fontScaleRange.upperBound)
        guard clamped != model.settings.fontScale else { return }
        model.settings.fontScale = clamped
    }

    public var currentServerNeedsLogin: Bool {
        model.selectedServerId.map { model.needsLogin.contains($0) } ?? false
    }

    var canSignOutCurrentServer: Bool {
        guard let id = model.selectedServerId else { return false }
        return !currentServerNeedsLogin && !model.isReadingCredentials(for: id)
    }

    public func signOutCurrentServer() async {
        guard canSignOutCurrentServer, let id = model.selectedServerId else { return }
        if sheet == nil { presentLogin(serverId: id) }
        await model.logout(serverId: id)
    }

    public func presentLoginIfNeeded() {
        guard sheet == nil, let id = model.selectedServerId, model.needsLogin.contains(id) else { return }
        presentLogin(serverId: id)
    }

    public func route(serverId: UUID, teamId: String?, channelId: String?, rootId: String? = nil) async {
        showMainWindow()
        guard model.servers.contains(where: { $0.id == serverId }) else { return }
        if model.selectedServerId != serverId { await model.select(serverId: serverId) }
        guard let session = await connectedSession(serverId), model.selectedSession === session else { return }
        let channelId = channelId.flatMap { $0.isEmpty ? nil : $0 }
        if let teamId, !teamId.isEmpty, session.teams.contains(where: { $0.id == teamId }),
           teamId != session.currentTeamId || channelId == nil {
            await session.selectTeam(teamId, channelId: channelId)
            guard session.currentTeamId == teamId else { return }
        } else if let channelId {
            await session.switchChannel(id: channelId)
        }
        guard model.selectedSession === session, channelId == nil || session.currentChannelId == channelId else { return }
        if let rootId, !rootId.isEmpty {
            send(.openThread(rootId: rootId))
        }
    }

    func connectedSession(_ serverId: UUID) async -> ServerSession? {
        let model = self.model
        let ready = await Observe.until(timeout: connectionTimeout) {
            model.session(for: serverId)?.connection == .connected || model.needsLogin.contains(serverId)
        }
        guard ready, let session = model.session(for: serverId), session.connection == .connected else {
            if model.needsLogin.contains(serverId) { presentLogin(serverId: serverId) }
            return nil
        }
        return session
    }

    func reportRouteError(_ message: String?) {
        lastRouteError = message
    }
}
