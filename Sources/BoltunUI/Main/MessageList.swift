import AppKit
import BoltunKit
import SwiftUI

struct ScrollFollowState: Equatable {
    var isAtBottom = true
    var lastPostId: String?
    var settled = false

    mutating func scrolled(atBottom: Bool) {
        isAtBottom = atBottom
        if atBottom { settled = true }
    }

    mutating func scrolled(atBottom: Bool, contentGrewInPlace: Bool) {
        scrolled(atBottom: atBottom || (contentGrewInPlace && isAtBottom))
    }

    mutating func postsChanged(postIds: [String], lastIsMine: Bool) -> Bool {
        let newLast = postIds.last
        let previous = lastPostId
        lastPostId = newLast
        guard let newLast, newLast != previous else { return false }
        guard previous != nil else { return true }
        return isAtBottom || lastIsMine
    }

    mutating func jumpedToBottom() {
        isAtBottom = true
    }
}

struct ScrollMetrics: Equatable {
    var distanceFromTop: CGFloat
    var distanceFromBottom: CGFloat
    var contentHeight: CGFloat = 0
    var containerHeight: CGFloat = 0
    var containerWidth: CGFloat = 0

    static let bottomThreshold: CGFloat = 100
    static let loadOlderThreshold: CGFloat = 600

    var isAtBottom: Bool { distanceFromBottom <= Self.bottomThreshold }

    func grewInPlace(from old: ScrollMetrics) -> Bool {
        contentHeight > old.contentHeight && abs(distanceFromTop - old.distanceFromTop) < 0.5
    }
    var shouldLoadOlder: Bool { distanceFromTop < Self.loadOlderThreshold }
    var zone: ScrollZone { ScrollZone(atBottom: isAtBottom, nearTop: shouldLoadOlder) }

    func crossedToastThreshold(from old: ScrollMetrics, threshold: CGFloat) -> Bool {
        isAtBottom != old.isAtBottom || (distanceFromBottom > threshold) != (old.distanceFromBottom > threshold)
    }

    func isVisible(_ frame: CGRect) -> Bool {
        frame.maxY > 0 && frame.minY < containerHeight
    }
}

struct ScrollZone: Equatable {
    var atBottom = true
    var nearTop = false

    static func shouldLoadOlder(zone: ScrollZone, timeline: ChannelTimeline) -> Bool {
        zone.nearTop && timeline.loaded && timeline.hasMoreOlder && !timeline.isLoading
    }
}

extension ScrollPosition {
    mutating func forceScroll(to edge: Edge, edgeItemId: String?) {
        if self.edge == edge, let edgeItemId {
            scrollTo(id: edgeItemId, anchor: edge == .top ? .top : .bottom)
        } else {
            scrollTo(edge: edge)
        }
    }
}

struct TimelineHead: Equatable {
    var firstPostId: String?
    var hasMoreOlder = true

    init(_ timeline: ChannelTimeline) {
        firstPostId = timeline.postIds.first
        hasMoreOlder = timeline.hasMoreOlder
    }
}

struct TimelineReadiness: Equatable {
    var loaded: Bool
    var isLoading: Bool

    init(_ timeline: ChannelTimeline) {
        loaded = timeline.loaded
        isLoading = timeline.isLoading
    }

    var isReady: Bool { loaded && !isLoading }
}

struct ToastSignature: Equatable {
    var postCount: Int
    var lastPostId: String?
    var lastViewedAt: Int64

    init(_ timeline: ChannelTimeline) {
        postCount = timeline.postIds.count
        lastPostId = timeline.postIds.last
        lastViewedAt = timeline.lastViewedAtOnOpen
    }
}

enum InitialPositioning: Equatable {
    case pending
    case positioning
    case done
}

@MainActor
final class ScrollTracker {
    enum Motion { case alignment, focus, bottom }

    private var task: Task<Void, Never>?
    private(set) var motion: Motion?
    let activity = ScrollActivity()
    var userScrolling: Bool { activity.userScrolling }
    private var loadingOlder = false
    var follow = ScrollFollowState()
    var head: TimelineHead?
    var metrics = ScrollMetrics(distanceFromTop: 0, distanceFromBottom: 0)
    var newMessagesLineVisible = false
    var frames: [String: CGRect] = [:]
    var visibleIds: [String] = []

    nonisolated static let searchStride: CGFloat = 0.8

    func move(_ motion: Motion, action: @escaping @MainActor () async -> Void) {
        cancelMotion()
        self.motion = motion
        task = Task {
            guard !Task.isCancelled else { return }
            await action()
            guard !Task.isCancelled else { return }
            self.motion = nil
            task = nil
        }
    }

    func cancelMotion() {
        task?.cancel()
        task = nil
        motion = nil
    }

    func phaseChanged(_ phase: ScrollPhase) {
        activity.phase = phase
        if activity.gestureActive { beganScrolling() }
    }

    func wheelChanged(_ active: Bool) {
        activity.wheelActive = active
        if active { beganScrolling() }
    }

    private func beganScrolling() {
        cancelMotion()
        follow.settled = true
        follow.scrolled(atBottom: metrics.isAtBottom)
    }

    func beginLoadingOlder(timeline: ChannelTimeline) -> Bool {
        guard follow.settled, !loadingOlder, ScrollZone.shouldLoadOlder(zone: metrics.zone, timeline: timeline) else { return false }
        loadingOlder = true
        return true
    }

    func finishedLoadingOlder() {
        loadingOlder = false
    }

    func compensation(head newHead: TimelineHead, old: ScrollMetrics, new: ScrollMetrics, settled: Bool) -> CGFloat? {
        let previous = head
        head = newHead
        guard settled, let previous, previous != newHead, new.contentHeight != old.contentHeight, !old.isAtBottom else { return nil }
        if userScrolling {
            let heightChange = new.contentHeight - old.contentHeight
            let movement = new.distanceFromTop - old.distanceFromTop
            guard heightChange > 0, abs(movement) < abs(movement - heightChange) else { return nil }
            return max(0, new.distanceFromTop + heightChange)
        }
        return Self.compensatedOffset(preserving: old.distanceFromBottom, in: new)
    }

    nonisolated static func compensatedOffset(preserving distance: CGFloat, in metrics: ScrollMetrics) -> CGFloat? {
        guard abs(metrics.distanceFromBottom - distance) > 1 else { return nil }
        return max(0, metrics.contentHeight - metrics.containerHeight - distance)
    }

    func liveFrame(of id: String) -> CGRect? {
        visibleIds.isEmpty || visibleIds.contains(id) ? frames[id] : nil
    }

    func visibleRange<Row>(in items: [TimelineElement<Row>]) -> ClosedRange<Int>? {
        let visible = Set(visibleIds)
        guard !visible.isEmpty,
              let first = items.firstIndex(where: { visible.contains($0.id) }),
              let last = items.lastIndex(where: { visible.contains($0.id) }) else { return nil }
        return first...last
    }

    nonisolated static func alignmentStep(
        frame: CGRect?,
        metrics: ScrollMetrics,
        targetIndex: Int? = nil,
        visible: ClosedRange<Int>? = nil,
        clearance: CGFloat = UnreadScrollTarget.toastClearance
    ) -> AlignmentStep {
        guard let frame else {
            guard let targetIndex, let visible else { return .scrollToItem }
            let stride = max(metrics.containerHeight * searchStride, 1)
            if targetIndex < visible.lowerBound { return .scroll(max(0, metrics.distanceFromTop - stride)) }
            if targetIndex > visible.upperBound { return .scroll(metrics.distanceFromTop + min(stride, max(metrics.distanceFromBottom, 0))) }
            return .scrollToItem
        }
        let delta = frame.minY - clearance
        if abs(delta) <= 1 { return .done }
        if delta > 0 && metrics.distanceFromBottom <= 1 { return .done }
        if delta < 0 && metrics.distanceFromTop <= 0 { return .done }
        return .scroll(max(0, metrics.distanceFromTop + delta))
    }
}

enum AlignmentStep: Equatable {
    case scrollToItem
    case scroll(CGFloat)
    case done
}

struct MessageListView: View {
    let workspace: Workspace
    let channelId: String

    var body: some View {
        MessageScrollView(workspace: workspace, channelId: channelId, layout: workspace.channelLayout(channelId: channelId))
    }
}

private struct MessageScrollView: View {
    let workspace: Workspace
    let channelId: String
    let layout: TimelineLayout
    private var items: [TimelineLayout.Entry] { layout.entries }

    @State private var position = ScrollPosition(edge: .bottom)
    @State private var initial = InitialPositioning.pending
    @State private var tracker = ScrollTracker()
    @State private var mountId = UUID()

    var body: some View {
        let session = workspace.session
        let tracked = UnreadScrollTarget.trackedIds(items: items)
        let timeline = session.timelines[channelId] ?? ChannelTimeline()
        let head = TimelineHead(timeline)
        let lastPost = timeline.postIds.last.flatMap { session.posts[$0] }
        let highlighted = workspace.highlightedPostId
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if timeline.loaded && !timeline.hasMoreOlder {
                    ChannelIntro(workspace: workspace, channelId: channelId)
                } else if !timeline.loaded {
                    ProgressView()
                        .controlSize(.small)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                }
                ForEach(items) { entry in
                    TimelineEntryView(
                        layout: layout,
                        entry: entry,
                        workspace: workspace,
                        highlightedPostId: highlighted,
                        onFrame: frameHandler(tracked: tracked.contains(entry.id))
                    )
                }
            }
            .environment(tracker.activity)
            .scrollTargetLayout()
            .padding(.bottom, 10)
            .background {
                WheelScrolling(activity: tracker.activity) { active in
                    tracker.wheelChanged(active)
                    handleManualScroll()
                }
            }
        }
        .overlay(alignment: .top) {
            if timeline.loaded && timeline.isLoading && timeline.hasMoreOlder {
                ProgressView()
                    .controlSize(.small)
                    .padding(6)
                    .background(.regularMaterial, in: Circle())
                    .padding(.top, 8)
                    .allowsHitTesting(false)
            }
        }
        .defaultScrollAnchor(.bottom)
        .scrollPosition($position)
        .onScrollPhaseChange { _, phase in
            tracker.phaseChanged(phase)
            handleManualScroll()
        }
        .onDisappear {
            tracker.cancelMotion()
            if initial == .positioning { initial = .pending }
        }
        .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.01) { ids in
            tracker.visibleIds = ids
            AutomationProbe.shared.rowsVisible(channelId: channelId, ids: ids)
        }
        .onScrollGeometryChange(for: ScrollMetrics.self) { geometry in
            ScrollMetrics(
                distanceFromTop: geometry.contentOffset.y + geometry.contentInsets.top,
                distanceFromBottom: geometry.contentSize.height - geometry.contentOffset.y - geometry.containerSize.height,
                contentHeight: geometry.contentSize.height,
                containerHeight: geometry.containerSize.height,
                containerWidth: geometry.containerSize.width
            )
        } action: { old, metrics in
            scrolled(old: old, metrics: metrics, head: head)
        }
        .onChange(of: lastPost?.id, initial: true) {
            postsChanged()
        }
        .onChange(of: ToastSignature(timeline)) {
            toast?.postsChanged()
        }
        .onChange(of: TimelineReadiness(timeline), initial: true) {
            startInitialPositioning()
        }
        .onChange(of: workspace.channelToast.remountRequest) {
            initial = .pending
            workspace.scrollReport.positioned = false
            startInitialPositioning()
        }
        .onChange(of: workspace.scrollRequest, initial: true) { _, request in
            apply(request)
        }
        .overlay(alignment: .top) {
            if toast != nil {
                ChannelToastOverlay(model: workspace.channelToast, now: workspace.now(), calendar: workspace.calendar)
            }
        }
    }

    private var toast: ChannelToastModel? {
        workspace.channelToast.mountId == mountId ? workspace.channelToast : nil
    }

    private var isSettled: Bool {
        tracker.follow.settled && initial == .done && tracker.motion == nil
    }

    private func handleManualScroll() {
        guard tracker.userScrolling, initial != .pending else { return }
        if initial != .done { initial = .done }
        if toast?.positioned == false { finishInitialPositioning() }
    }

    private func prepareToast() {
        let model = workspace.channelToast
        guard model.mountId != mountId else { return }
        model.farFromBottomThreshold = Double(NSScreen.main?.frame.height ?? 900) * 3
        model.begin(channelId: channelId, mountId: mountId)
        if tracker.metrics.containerWidth > 0 { model.resized(width: tracker.metrics.containerWidth) }
    }

    private func scrolled(old: ScrollMetrics, metrics: ScrollMetrics, head: TimelineHead) {
        if tracker.metrics.containerWidth != metrics.containerWidth { toast?.resized(width: metrics.containerWidth) }
        tracker.metrics = metrics
        if let offset = tracker.compensation(head: head, old: old, new: metrics, settled: isSettled) {
            tracker.activity.scrollOnce(to: offset)
            return
        }
        report(metrics)
        guard initial == .done else { return }
        tracker.follow.scrolled(atBottom: metrics.isAtBottom, contentGrewInPlace: metrics.grewInPlace(from: old))
        if metrics.shouldLoadOlder, let current = workspace.session.timelines[channelId] { loadOlderIfNeeded(current) }
        if let toast, metrics.crossedToastThreshold(from: old, threshold: toast.farFromBottomThreshold) {
            toast.scrolled(atBottom: metrics.isAtBottom, offsetFromBottom: metrics.distanceFromBottom)
        }
    }

    private func loadOlderIfNeeded(_ timeline: ChannelTimeline) {
        guard tracker.metrics.containerHeight > 0, tracker.beginLoadingOlder(timeline: timeline) else { return }
        workspace.scrollReport.loadOlderRequests += 1
        Task {
            await workspace.session.loadOlder(channelId: channelId)
            tracker.finishedLoadingOlder()
        }
    }

    private func postsChanged() {
        let session = workspace.session
        let postIds = session.timelines[channelId]?.postIds ?? []
        let lastIsMine = postIds.last.flatMap { session.posts[$0] }?.userId == session.myId
        let follows = tracker.follow.postsChanged(postIds: postIds, lastIsMine: lastIsMine)
        guard follows, initial == .done, !tracker.userScrolling, tracker.motion == nil || tracker.motion == .bottom else { return }
        scrollToBottom(lastItemId: items.last?.id, animated: true)
    }

    private func startInitialPositioning() {
        prepareToast()
        guard initial == .pending else { return }
        let timeline = workspace.session.timelines[channelId] ?? ChannelTimeline()
        guard TimelineReadiness(timeline).isReady else { return }
        let target = UnreadScrollTarget.initial(items: items, startFromNewest: workspace.channelToast.startFromNewest)
        workspace.scrollReport.channelId = channelId
        workspace.scrollReport.initialTarget = target.description
        switch target {
        case .bottom:
            initial = .positioning
            position.forceScroll(to: .bottom, edgeItemId: items.last?.id)
            tracker.move(.bottom) {
                try? await Task.sleep(for: Self.settleDelay)
                guard !Task.isCancelled else { return }
                initial = .done
                finishInitialPositioning()
                if let current = workspace.session.timelines[channelId] { loadOlderIfNeeded(current) }
            }
        case .top(let id):
            initial = .positioning
            alignTop(id) {
                initial = .done
                tracker.follow.settled = true
                finishInitialPositioning()
            }
        }
    }

    private func finishInitialPositioning() {
        let metrics = tracker.metrics
        tracker.follow.scrolled(atBottom: metrics.isAtBottom)
        workspace.scrollReport.positioned = true
        toast?.positioned(atBottom: metrics.isAtBottom, offsetFromBottom: metrics.distanceFromBottom, newMessagesLineVisible: tracker.newMessagesLineVisible)
    }

    private func cancelInitialPositioning() {
        tracker.cancelMotion()
        let needsPosition = initial != .pending && toast?.positioned == false
        initial = .done
        if needsPosition { finishInitialPositioning() }
    }

    private func alignTop(_ id: String, completion: @escaping @MainActor () -> Void) {
        tracker.move(.alignment) {
            let index = items.firstIndex { $0.id == id }
            for pass in 0..<Self.alignPassLimit {
                try? await Task.sleep(for: Self.settleDelay)
                guard !Task.isCancelled else { return }
                let frame = tracker.liveFrame(of: id)
                let searching = pass > 0 && frame == nil
                let step = ScrollTracker.alignmentStep(
                    frame: frame,
                    metrics: tracker.metrics,
                    targetIndex: index,
                    visible: searching ? tracker.visibleRange(in: items) : nil
                )
                switch step {
                case .scrollToItem:
                    position.scrollTo(id: id, anchor: pass.isMultiple(of: 2) ? .top : .topLeading)
                case .scroll(let offset):
                    position.scrollTo(y: offset)
                case .done:
                    completion()
                    return
                }
            }
            completion()
        }
    }

    private func frameHandler(tracked: Bool) -> ((String, CGRect?) -> Void)? {
        tracked ? { itemFrameChanged($0, $1) } : nil
    }

    private func itemFrameChanged(_ id: String, _ frame: CGRect?) {
        tracker.frames[id] = frame
        guard id == UnreadScrollTarget.newMessagesId else { return }
        guard let frame else {
            tracker.newMessagesLineVisible = false
            workspace.scrollReport.newMessagesLineTop = nil
            return
        }
        let visible = tracker.metrics.isVisible(frame)
        tracker.newMessagesLineVisible = visible
        workspace.scrollReport.newMessagesLineTop = frame.minY
        if visible { toast?.newMessagesLineVisible() }
    }

    private func report(_ metrics: ScrollMetrics) {
        var report = workspace.scrollReport
        if report.channelId != channelId { report = ScrollReport(channelId: channelId) }
        report.distanceFromTop = metrics.distanceFromTop
        report.distanceFromBottom = metrics.distanceFromBottom
        report.contentHeight = metrics.contentHeight
        report.containerHeight = metrics.containerHeight
        workspace.scrollReport = report
    }

    private func apply(_ request: ScrollRequest?) {
        guard let request, request.channelId == channelId, request.sequence > workspace.handledScrollSequence else { return }
        workspace.handledScrollSequence = request.sequence
        switch request.target {
        case .top:
            cancelInitialPositioning()
            tracker.follow.settled = true
            let head = tracker.head
            tracker.move(.alignment) {
                position.scrollTo(edge: .top)
                try? await Task.sleep(for: Self.settleDelay)
                guard !Task.isCancelled, tracker.head == head, tracker.metrics.distanceFromTop > 1 else { return }
                tracker.activity.scrollOnce(to: 0)
            }
        case .bottom:
            cancelInitialPositioning()
            tracker.follow.jumpedToBottom()
            scrollToBottom(lastItemId: items.last?.id)
        case .newMessages:
            guard initial == .done, case .top(let id)? = UnreadScrollTarget.newMessages(items: items) else { return }
            alignTop(id) {}
        case .post(let postId):
            focus(postId)
        }
    }

    private func scrollToBottom(lastItemId: String?, animated: Bool = false) {
        tracker.move(.bottom) {
            withAnimation(animated ? .easeOut(duration: 0.15) : nil) {
                position.forceScroll(to: .bottom, edgeItemId: lastItemId)
            }
            if animated { try? await Task.sleep(for: .milliseconds(150)) }
            for _ in 0..<4 {
                try? await Task.sleep(for: Self.settleDelay)
                guard !Task.isCancelled, tracker.metrics.distanceFromBottom > 1 else { return }
                position.forceScroll(to: .bottom, edgeItemId: lastItemId)
            }
        }
    }

    private func focus(_ postId: String) {
        initial = .done
        tracker.follow.scrolled(atBottom: false)
        tracker.move(.focus) {
            for delay in Self.focusPasses {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
                position.scrollTo(id: postId, anchor: .center)
            }
            try? await Task.sleep(for: Self.settleDelay)
            guard !Task.isCancelled else { return }
            tracker.follow.settled = true
            let metrics = tracker.metrics
            workspace.scrollReport.positioned = true
            toast?.focused(atBottom: metrics.isAtBottom, offsetFromBottom: metrics.distanceFromBottom)
        }
    }

    static let focusPasses: [Duration] = [.milliseconds(30), .milliseconds(120), .milliseconds(300)]
    static let alignPassLimit = 100
    static let settleDelay: Duration = .milliseconds(40)
}

struct ChannelIntro: View {
    let workspace: Workspace
    let channelId: String

    var body: some View {
        let session = workspace.session
        if let channel = session.channels[channelId] {
            let name = session.displayName(channel: channel)
            VStack(alignment: .leading, spacing: 6) {
                if let profile = ProfilePresentation.direct(channel, me: session.myId, surface: .intro) {
                    DirectProfileButton(workspace: workspace, channel: channel, profile: profile)
                } else {
                    Text(name)
                        .scaledFont(22, weight: .bold)
                        .foregroundStyle(Theme.textPrimary)
                }
                Text(ChannelIntro.text(for: channel, name: name))
                    .scaledFont(13)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 20)
            .padding(.top, 28)
            .padding(.bottom, 12)
            .onAppear { AutomationProbe.shared.introVisible(channelId: channelId) }
        }
    }

    static func text(for channel: Channel, name: String) -> String {
        switch channel.type {
        case .direct: return "This is the start of your conversation with \(name)."
        case .group: return "This is the start of your group conversation."
        case .open, .private:
            let purpose = channel.purpose.trimmingCharacters(in: .whitespacesAndNewlines)
            return purpose.isEmpty ? "This is the start of ~\(name)." : "This is the start of ~\(name). \(purpose)"
        }
    }
}
