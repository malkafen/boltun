import AppKit
import QuartzCore
import SwiftUI

struct WheelMotion {
    static let duration: TimeInterval = 0.14

    private struct Step {
        let distance: CGFloat
        let start: TimeInterval
        var delivered: CGFloat = 0
    }

    private var steps: [Step] = []
    var isActive: Bool { !steps.isEmpty }

    mutating func add(_ delta: CGFloat, at time: TimeInterval) {
        if let last = steps.last, last.distance.sign != delta.sign {
            steps.removeAll(keepingCapacity: true)
        }
        steps.append(Step(distance: delta, start: time))
    }

    mutating func step(at time: TimeInterval) -> CGFloat {
        var delta: CGFloat = 0
        for index in steps.indices {
            let step = steps[index]
            let t = min(1, max(0, (time - step.start) / Self.duration))
            let progress = t * t * (3 - 2 * t)
            let next = step.distance * progress
            delta += next - step.delivered
            steps[index].delivered = next
        }
        steps.removeAll { $0.distance == $0.delivered }
        return delta
    }
}

@MainActor
@Observable
final class ScrollActivity {
    var phase: ScrollPhase = .idle
    var wheelActive = false
    @ObservationIgnored weak var surface: WheelSurface?

    var gestureActive: Bool { phase == .interacting || phase == .decelerating }
    var userScrolling: Bool { gestureActive || wheelActive }
    var allowsHover: Bool { phase == .idle && !wheelActive }

    func scrollOnce(to y: CGFloat) {
        guard let scroll = surface?.enclosingScrollView else { return }
        let clip = scroll.contentView
        var bounds = clip.bounds
        bounds.origin.y = y
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
        scroll.reflectScrolledClipView(clip)
    }
}

struct WheelScrolling: NSViewRepresentable {
    var activity: ScrollActivity?
    var onActivity: @MainActor (Bool) -> Void = { _ in }

    func makeNSView(context: Context) -> WheelSurface {
        let view = WheelSurface()
        activity?.surface = view
        view.onActivity = onActivity
        return view
    }

    func updateNSView(_ view: WheelSurface, context: Context) {
        view.onActivity = onActivity
    }

    static func dismantleNSView(_ view: WheelSurface, coordinator: ()) {
        view.detach()
    }
}

final class WheelSurface: NSView {
    var onActivity: @MainActor (Bool) -> Void = { _ in }
    private var monitor: Any?
    private var link: CADisplayLink?
    private var motion = WheelMotion()
    private var remainder: CGFloat = 0

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        detach()
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .leftMouseDown, .keyDown]) { [weak self] event in
            let handled = MainActor.assumeIsolated {
                self?.handle(event, in: event.window, at: event.locationInWindow) == true
            }
            return handled ? nil : event
        }
    }

    func detach() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        stop()
    }

    private func stop() {
        guard let link else { return }
        link.invalidate()
        self.link = nil
        motion = WheelMotion()
        remainder = 0
        onActivity(false)
    }

    func handle(_ event: NSEvent, in eventWindow: NSWindow?, at location: NSPoint) -> Bool {
        guard event.type == .scrollWheel, !event.hasPreciseScrollingDeltas,
              event.phase.isEmpty, event.momentumPhase.isEmpty,
              event.scrollingDeltaX == 0, event.scrollingDeltaY != 0,
              event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
              let window, eventWindow === window, let scroll = enclosingScrollView,
              window.contentView?.hitTest(location)?.enclosingScrollView === scroll,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            stop()
            return false
        }
        return scrollBy(-event.scrollingDeltaY * scroll.verticalLineScroll, in: scroll)
    }

    func scrollBy(_ delta: CGFloat, in scroll: NSScrollView) -> Bool {
        let clip = scroll.contentView
        var proposed = clip.bounds
        proposed.origin.y += delta
        guard clip.isFlipped, clip.constrainBoundsRect(proposed).minY != clip.bounds.minY else {
            stop()
            return false
        }
        motion.add(delta, at: CACurrentMediaTime())
        if link == nil {
            let link = scroll.displayLink(target: self, selector: #selector(tick))
            link.add(to: .main, forMode: .common)
            self.link = link
            onActivity(true)
        }
        return true
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard let scroll = enclosingScrollView else { return stop() }
        let clip = scroll.contentView
        var proposed = clip.bounds
        proposed.origin.y += motion.step(at: link.targetTimestamp) + remainder
        let origin = clip.constrainBoundsRect(proposed).origin
        clip.scroll(to: origin)
        scroll.reflectScrolledClipView(clip)
        remainder = proposed.minY - clip.bounds.minY
        if !motion.isActive || abs(remainder) > 1 { stop() }
    }
}
