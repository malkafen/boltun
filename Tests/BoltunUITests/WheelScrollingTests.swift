import AppKit
@testable import BoltunKit
import BoltunMarkup
import SwiftUI
import Testing
@testable import BoltunUI

@Suite struct WheelMotionTests {
    @Test(arguments: [24, 30, 48, 60, 80, 90, 120, 144])
    func travelDependsOnTimeAndFinishesExactly(hz: Int) {
        var motion = WheelMotion()
        motion.add(120, at: 0)
        var travel: CGFloat = 0
        for frame in 1...hz {
            let delta = motion.step(at: Double(frame) / Double(hz))
            #expect(delta >= 0)
            travel += delta
        }
        #expect(abs(travel - 120) < 0.001)
        #expect(!motion.isActive)
    }

    @Test(arguments: [24, 30, 60, 120])
    func aNotchAcceleratesAndSlowsWithoutAnInitialJump(hz: Int) {
        var motion = WheelMotion()
        motion.add(120, at: 0)
        let frames = Int(ceil(WheelMotion.duration * Double(hz)))
        let deltas = (1...frames).map { motion.step(at: Double($0) / Double(hz)) }
        let middle = deltas[frames / 2]
        #expect(deltas[0] > 0 && deltas[0] < middle)
        #expect(deltas[frames - 1] < middle)
        #expect(deltas.allSatisfy { $0 < 60 })
    }

    @Test func changingCadenceAndSkippingFramesPreservesDistance() {
        var motion = WheelMotion()
        motion.add(-80, at: 0)
        let first = motion.step(at: 1.0 / 120)
        let second = motion.step(at: 0.07)
        #expect(abs(first + second + 40) < 0.001)
        motion.add(-40, at: 0.07)
        #expect(abs(motion.step(at: 1) + 80) < 0.001)
        #expect(motion.step(at: 2) == 0)
    }

    @Test func repeatedTicksKeepTheirTimingAcrossRefreshRates() {
        func travel(hz: Int) -> CGFloat {
            var motion = WheelMotion()
            var travel: CGFloat = 0
            motion.add(60, at: 0)
            for frame in 1...(hz / 10) {
                if frame == hz / 10 { motion.add(30, at: 0.09) }
                travel += motion.step(at: Double(frame) / Double(hz))
            }
            return travel
        }
        #expect(abs(travel(hz: 30) - travel(hz: 120)) < 0.001)
    }

    @Test func reversingImmediatelyDiscardsUnfinishedMovement() {
        var motion = WheelMotion()
        motion.add(100, at: 0)
        #expect(motion.step(at: 0.02) > 0)
        motion.add(-15, at: 0.02)
        #expect(motion.step(at: 0.03) < 0)
        #expect(motion.step(at: 1) < 0)
        #expect(!motion.isActive)
    }
}

@Suite @MainActor struct WheelScrollingTests {
    private func surface(in view: NSView) -> WheelSurface? {
        if let surface = view as? WheelSurface { return surface }
        for child in view.subviews {
            if let surface = surface(in: child) { return surface }
        }
        return nil
    }

    @Test(.enabled(if: InteractiveSession.available)) func wheelMovesTheHostedListAndStopsAtTheEdge() throws {
        var activity: [Bool] = []
        let host = NSHostingView(rootView: ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(0..<100, id: \.self) { Text("Row \($0)").frame(height: 30) }
            }
            .background { WheelScrolling { activity.append($0) } }
        })
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        defer {
            window.contentView = nil
            window.close()
        }
        MainSnapshot.pump(0.15)
        let surface = try #require(self.surface(in: host))
        let scroll = try #require(surface.enclosingScrollView)
        let top = scroll.contentView.bounds.minY
        #expect(!surface.scrollBy(-30, in: scroll))
        #expect(surface.scrollBy(80, in: scroll))
        #expect(surface.scrollBy(40, in: scroll))
        MainSnapshot.pump(0.5)
        #expect(abs(scroll.contentView.bounds.minY - top - 120) <= 1)
        #expect(activity == [true, false])
        let point = NSPoint(x: 150, y: 150)
        let line = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 3, wheel2: 0, wheel3: 0))
        let pixel = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 3, wheel2: 0, wheel3: 0))
        let wheel = try #require(NSEvent(cgEvent: line))
        let trackpad = try #require(NSEvent(cgEvent: pixel))
        #expect(!surface.handle(wheel, in: nil, at: point))
        #expect(!surface.handle(wheel, in: window, at: NSPoint(x: -10, y: -10)))
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            #expect(surface.handle(wheel, in: window, at: point))
            #expect(!surface.handle(trackpad, in: window, at: point))
            #expect(activity == [true, false, true, false])
        }
        #expect(surface.scrollBy(-40, in: scroll))
        surface.detach()
        #expect(activity.suffix(2) == [true, false])
    }

    @Test func hoverActionsWaitForBothMomentumAndWheelMotionToEnd() {
        let tracker = ScrollTracker()
        #expect(tracker.activity.allowsHover)
        tracker.phaseChanged(.interacting)
        #expect(!tracker.activity.allowsHover)
        tracker.phaseChanged(.decelerating)
        #expect(!tracker.activity.allowsHover)
        tracker.wheelChanged(true)
        tracker.phaseChanged(.idle)
        #expect(!tracker.activity.allowsHover)
        tracker.wheelChanged(false)
        #expect(tracker.activity.allowsHover)
    }

    @Test func ordinaryParagraphsSkipMentionTracking() {
        let context = TimelineContext(myId: "me", myUsername: "me")
        let post = Post(id: "sample", userId: "alice", channelId: "town", message: "Hello")
        var row = TimelineBuilder.row(for: post, previous: nil, continuation: false, context: context)
        var text = AttributedString("Hello")
        text.link = URL(string: "https://example.com")
        row.blocks = [.paragraph(text)]
        #expect(!row.needsMentionTracking)
        text.link = MarkupLink.mentionURL("alice")
        row.blocks = [.paragraph(text)]
        #expect(row.needsMentionTracking)
        row.blocks = [.quote([.paragraph(text)])]
        #expect(row.needsMentionTracking)
    }

    @Test(.enabled(if: InteractiveSession.available))
    func returningToLatestAfterAHistoryPrependDoesNotRestoreAnOldOffset() async throws {
        let workspace = Fixture.workspace()
        let posts = (0..<160).map { index in
            Post(id: "sample\(index)", createAt: Fixture.minutes(Double(index) / 10),
                 userId: index.isMultiple(of: 4) ? "alice" : "bob", channelId: "town",
                 message: index.isMultiple(of: 7) ? "**Post** \(index)\n\n> A quote\n\n- Item" : "Post \(index)")
        }
        var timeline = ChannelTimeline()
        timeline.loaded = true
        timeline.hasMoreOlder = false
        timeline.postIds = posts.dropFirst(40).map(\.id)
        workspace.session.posts = Dictionary(uniqueKeysWithValues: posts.map { ($0.id, $0) })
        workspace.session.timelines = ["town": timeline]
        let harness = ChannelToastViewTests()
        let window = harness.host(workspace, size: CGSize(width: 800, height: 480))
        window.orderBack(nil)
        defer {
            window.contentView = nil
            window.close()
        }
        try #require(await harness.waitUntil { workspace.scrollReport.positioned })
        let host = try #require(window.contentView)
        let surface = try #require(self.surface(in: host))
        let scroll = try #require(surface.enclosingScrollView)
        #expect(surface.scrollBy(-1800, in: scroll))
        await harness.settle(.milliseconds(350))
        let before = workspace.scrollReport
        try #require(before.distanceFromBottom > 1000)
        workspace.session.timelines["town"]?.postIds = posts.map(\.id)
        try #require(await harness.waitUntil { workspace.scrollReport.contentHeight > before.contentHeight })
        await harness.settle(.milliseconds(200))
        #expect(abs(workspace.scrollReport.distanceFromBottom - before.distanceFromBottom) < 480)
        #expect(surface.scrollBy(workspace.scrollReport.contentHeight, in: scroll))
        await harness.settle(.milliseconds(450))
        #expect(workspace.scrollReport.distanceFromBottom < 12)
    }

    @Test func wheelInterruptsJumpsAndKeepsGestureOwnershipSeparate() {
        let tracker = ScrollTracker()
        tracker.move(.focus) {}
        tracker.wheelChanged(true)
        #expect(tracker.motion == nil)
        tracker.phaseChanged(.idle)
        #expect(tracker.userScrolling)
        tracker.phaseChanged(.interacting)
        tracker.wheelChanged(false)
        #expect(tracker.userScrolling)
        tracker.phaseChanged(.idle)
        #expect(!tracker.userScrolling)
    }

    @Test func historyPreservesMovementWithoutCorrectingNativeAnchoringTwice() {
        let before = ScrollMetrics(distanceFromTop: 300, distanceFromBottom: 900, contentHeight: 1800, containerHeight: 600)
        var timeline = ChannelTimeline()
        timeline.postIds = ["a", "b"]
        let oldHead = TimelineHead(timeline)
        timeline.postIds.insert("older", at: 0)
        let tracker = ScrollTracker()
        tracker.phaseChanged(.decelerating)
        tracker.head = oldHead
        let growing = ScrollMetrics(distanceFromTop: 270, distanceFromBottom: 2130, contentHeight: 3000, containerHeight: 600)
        #expect(tracker.compensation(head: TimelineHead(timeline), old: before, new: growing, settled: true) == 1470)
        tracker.head = oldHead
        let anchored = ScrollMetrics(distanceFromTop: 1470, distanceFromBottom: 930, contentHeight: 3000, containerHeight: 600)
        #expect(tracker.compensation(head: TimelineHead(timeline), old: before, new: anchored, settled: true) == nil)
    }

    @Test func preparationIsBoundedAndReusesOnlyMatchingMarkup() async throws {
        let posts = (0..<100).map { Post(id: "p\($0)", userId: "alice", channelId: "town", message: "Hi **\($0)**") }
        let layout = TimelineLayout(posts: posts, context: TimelineContext(myId: "me", myUsername: "me"))
        let entry = try #require(layout.entries.first { $0.id == "p40" })
        let nearby = layout.nearbyPosts(for: entry)
        #expect(nearby.count == 16)
        #expect(nearby.prefix(2).map(\.id) == ["p32", "p48"])
        #expect(layout.nearbyPosts(for: .newMessages).isEmpty)
        let cache = RenderCache()
        let context = MarkupContext()
        await cache.prepare(nearby, context: context)
        #expect(cache.renders == nearby.count)
        for post in nearby { _ = cache.blocks(for: post, context: context) }
        await cache.prepare(nearby, context: context)
        #expect(cache.renders == nearby.count)
        _ = cache.blocks(for: posts[32], context: MarkupContext(myUsername: "new"))
        #expect(cache.renders == nearby.count + 1)
    }

    @Test func preparationSkipsDeletedAndEphemeralContent() async {
        let cache = RenderCache()
        let deleted = Post(id: "d", deleteAt: 123, userId: "alice", channelId: "town", message: "Deleted")
        let burn = Post(id: "b", userId: "alice", channelId: "town", message: "Private", type: PostType.burnOnRead)
        await cache.prepare([deleted, burn], context: MarkupContext())
        #expect(cache.renders == 0)
    }
}
