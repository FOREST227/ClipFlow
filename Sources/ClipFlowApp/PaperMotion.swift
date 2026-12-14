import SwiftUI

/// Normalized, reversible paper travel. The rear sheets give way before the active leaf settles.
enum PaperMotion {
    static let open: CGFloat = 0.34
    static let close: CGFloat = 0.245
    static let spread: TimeInterval = 0.28
    static let hover: TimeInterval = 0.15

    // Sample against elapsed time, not frame count. Shorten repeated input without
    // changing the resting pose or adding another timer to the display link.
    static func focusDuration(reversing: Bool, distance: CGFloat) -> TimeInterval {
        if reversing { return 0.095 }
        return hover - 0.035 * Double(unit((abs(distance) - 1) / 2))
    }

    static func springRate(distance: CGFloat, velocity: CGFloat) -> CGFloat {
        24 + 7 * smooth((abs(distance) - 1) / 2) + 6 * smooth(abs(velocity) / 14)
    }

    static func springStep(distance: CGFloat, velocity: CGFloat, dt: CGFloat) -> (CGFloat, CGFloat) {
        let rate = springRate(distance: distance, velocity: velocity)
        let decay = exp(-rate * dt)
        let c = velocity + rate * distance
        return ((distance + c * dt) * decay, (velocity - rate * c * dt) * decay)
    }

    static func arch(_ progress: CGFloat) -> CGFloat {
        let t = unit(progress)
        return 16 * t * t * (1 - t) * (1 - t)
    }

    static func unit(_ x: CGFloat) -> CGFloat { x.isFinite ? min(1, max(0, x)) : 0 }

    static func smooth(_ x: CGFloat) -> CGFloat {
        let t = unit(x)
        return t * t * (3 - 2 * t)
    }

    static func release(_ x: CGFloat) -> CGFloat {
        let t = 1 - unit(x)
        return 1 - t * t * t
    }

    struct Lift {
        let travel: CGFloat
        let rise: CGFloat
        let spread: CGFloat
        let bend: CGFloat
        let ink: CGFloat
        let retreat: CGFloat
        init(_ progress: CGFloat, reduced: Bool) {
            let p = reduced ? (progress > 0.5 ? CGFloat(1) : 0) : unit(progress)
            travel = p
            rise = release(p / 0.78)
            spread = smooth((p - 0.14) / 0.86)
            bend = reduced ? 0 : PaperMotion.arch(p)
            ink = smooth((p - 0.48) / 0.48)
            retreat = reduced ? 0 : smooth(p / 0.7)
        }
    }
}

/// One sampled transform for rendering, pointer hit-testing and inspector origin.
/// Coordinates are measured downward from the stage's upper-left corner.
@MainActor
struct PaperFanPose {
    let x: CGFloat
    let y: CGFloat
    let scale: CGFloat
    let degrees: Double

    init(slot: CGFloat, focus: CGFloat, inner: CGFloat, outer: CGFloat, opening: CGFloat, reduced: Bool) {
        let delta = slot - focus
        let distance = abs(delta)
        let lag = min(2, abs(slot)) * 0.085
        // Keep the selected sheet anchored from the first frame. Only the
        // wings unfold, even when the first display-link callback arrives late.
        let unfold = PaperMotion.release((opening - lag) / (1 - lag))
        let t = reduced ? 1 : 1 - (1 - unfold) * PaperMotion.smooth(abs(slot))
        let position = QuickPasteFanDeckView.interpolatedX(slotDelta: slot, inner: inner, outer: outer)
        // The inner leaves clear the stack first; the outer leaves catch up
        // along a shallow arc. This same pose feeds the pointer and inspector.
        let arc = PaperMotion.arch(t)
        x = position * (0.48 + 0.52 * t)
        y = reduced ? 0 : QuickPasteFanDeckView.interpolatedY(focusDist: distance) + (1 - t) * 18 - arc * (3 + min(distance, 2) * 2)
        degrees = reduced ? 0 : QuickPasteFanDeckView.interpolatedAngle(focusDelta: delta) * (0.24 + 0.76 * Double(t))
        scale = QuickPasteFanDeckView.interpolatedScale(focusDist: distance) * (0.96 + 0.04 * t)
    }

    func transform(stage: CGSize, card: CGSize) -> CGAffineTransform {
        let half = card.height / 2
        return CGAffineTransform(translationX: stage.width / 2 + x, y: stage.height / 2 + y + half)
            .rotated(by: degrees * .pi / 180)
            .translatedBy(x: 0, y: -half)
            .scaledBy(x: scale, y: scale)
            .translatedBy(x: -card.width / 2, y: -half)
    }
}

/// Publishing the actual presentation position avoids a second implicit hover animation
/// whose end point could get ahead of the pointer monitor. Idle panels have no ticker.
@MainActor
final class PaperFanMotion: ObservableObject {
    @Published private(set) var opening: CGFloat = 0
    @Published private(set) var focus: CGFloat = 0
    private let clock = DisplayLinkDriver()
    private var pendingPresentation: Task<Void, Never>?
    private var start: TimeInterval = 0
    private var focusDuration = PaperMotion.hover
    private var focusStart: TimeInterval = 0
    private var from: CGFloat = 0
    private var goal: CGFloat = 0

    func present(reduced: Bool) {
        stop()
        if focus != 0 { focus = 0 }
        goal = 0; from = 0
        let initial: CGFloat = reduced ? 1 : 0
        if opening != initial { opening = initial }
        guard !reduced else { return }
        // Keep display-link allocation off the first synchronous panel layout.
        // A panel dismissed in the same turn must never resurface via its clock.
        pendingPresentation = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            self.pendingPresentation = nil
            self.start = ProcessInfo.processInfo.systemUptime
            self.run()
        }
    }

    func target(_ value: CGFloat, reduced: Bool) {
        if reduced {
            stop()
            opening = 1; focus = value; goal = value; from = value
            return
        }
        guard value != goal else { return }
        focusDuration = PaperMotion.focusDuration(reversing: (goal - focus) * (value - focus) < 0,
                                                   distance: value - focus)
        from = focus
        goal = value
        focusStart = ProcessInfo.processInfo.systemUptime
        if pendingPresentation == nil { run() }
    }

    private func run() {
        clock.start { [weak self] in
            guard let self else { return }
            let now = ProcessInfo.processInfo.systemUptime
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                if self.opening < 1 { self.opening = PaperMotion.unit((now - self.start) / PaperMotion.spread) }
                if self.focus != self.goal {
                    let fraction = PaperMotion.release((now - self.focusStart) / self.focusDuration)
                    self.focus = fraction == 1 ? self.goal : self.from + (self.goal - self.from) * fraction
                }
            }
            if self.opening == 1 && self.focus == self.goal { self.clock.stop() }
        }
    }

    #if DEBUG
    /// Drive a deterministic presentation frame without a running display link.
    func sample(opening: CGFloat, focus: CGFloat) {
        stop()
        self.opening = PaperMotion.unit(opening)
        self.focus = focus
    }
    #endif

    func stop() {
        pendingPresentation?.cancel()
        pendingPresentation = nil
        clock.stop()
    }
}
