import BoltunKit
import Foundation

enum ChannelFilePreview: Equatable {
    case sheet
    case quickLook(URL)
}

extension Workspace {
    var channelFilesChannelId: String? {
        if case .channelFiles(let channelId) = rightPane { return channelId }
        return nil
    }

    var isChannelFilesEnabled: Bool { session.config.enableFileAttachments }

    func toggleChannelFiles() async {
        if channelFilesChannelId != nil {
            closeRightPane()
            return
        }
        guard let channelId = session.currentChannelId else { return }
        await showChannelFiles(channelId: channelId)
    }

    func showChannelFiles(channelId: String) async {
        if threadRootId != nil { closeRightPane() }
        rightPane = .channelFiles(channelId)
        await channelFiles.open(channelId: channelId)
    }

    func followChannelFiles(to channelId: String?) async {
        guard let current = channelFilesChannelId, let channelId, channelId != current else { return }
        await showChannelFiles(channelId: channelId)
    }

    func channelFileRow(_ file: FileInfo) -> ChannelFileRowModel {
        ChannelFileRowModel(file: file, session: session, now: now(), calendar: calendar)
    }

    func link(for file: FileInfo) -> String {
        Permalink.post(server: serverURL, teamName: currentTeamName, postId: file.postId)
    }

    func copyLink(_ file: FileInfo) {
        guard !file.postId.isEmpty else { return }
        pasteboard.clearContents()
        pasteboard.setString(link(for: file), forType: .string)
    }

    func openInChannel(_ file: FileInfo) async {
        guard !file.postId.isEmpty else { return }
        let sequence = beginScroll()
        let pane = rightPane
        guard let post = await session.openPermalink(postId: file.postId), pane == rightPane else { return }
        await highlight(postId: post.id, sequence: sequence, fallbackToThread: true)
    }

    func closeQuickLook() {
        guard let owner = quickLookOwner else { return }
        quickLookOwner = nil
        QuickLookPanel.shared.close(for: owner)
        for folder in previewFolders { try? FileManager.default.removeItem(at: folder) }
        previewFolders.removeAll()
    }

    @discardableResult
    func previewChannelFile(_ file: FileInfo, gallery: [FileInfo]? = nil) async -> ChannelFilePreview? {
        if file.isImage && file.kind != .svg {
            previewImage(file, in: gallery ?? channelFiles.files)
            return .sheet
        }
        let cacheID = session.client.cacheID
        guard let owner = quickLookOwner, let url = await previewCopy(of: file),
              !Task.isCancelled, owner == quickLookOwner, cacheID == session.client.cacheID else { return nil }
        quickLook(url)
        return .quickLook(url)
    }

    @discardableResult
    func previewCopy(of file: FileInfo) async -> URL? {
        guard let owner = quickLookOwner, !file.id.isEmpty, file.id != ".", file.id != "..",
              !file.id.contains("/"), !file.id.contains("\0") else { return nil }
        let root = previewDirectory.appending(path: "boltun-preview-\(owner.uuidString)")
        let folder = root.appending(path: session.client.cacheID.uuidString).appending(path: file.id)
        let destination = DownloadDestination.uniqueURL(in: folder, filename: file.name) { _ in false }
        if FileManager.default.fileExists(atPath: destination.path) { return destination }
        guard !preparingPreviews.contains(file.id) else { return nil }
        let cacheID = session.client.cacheID
        previewRequests[file.id] = (owner, cacheID)
        defer {
            if let pending = previewRequests[file.id], pending.owner == owner, pending.cacheID == cacheID {
                previewRequests[file.id] = nil
            }
        }
        do {
            let data = try await session.client.data(at: session.client.fileURL(id: file.id))
            guard owner == quickLookOwner, cacheID == session.client.cacheID else { return nil }
            try Task.checkCancellation()
            previewFolders.insert(root)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try data.write(to: destination, options: .atomic)
            return destination
        } catch {
            guard !Task.isCancelled, owner == quickLookOwner, cacheID == session.client.cacheID else { return nil }
            localError = "Preview failed: \(APIError.wrap(error).localizedDescription)"
            return nil
        }
    }
}
