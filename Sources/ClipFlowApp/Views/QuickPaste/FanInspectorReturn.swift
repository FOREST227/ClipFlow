import SwiftUI

/// A wing moves to the middle of the fan underneath its inspector. Capture both
/// unscaled frames before presentation so the dimmed background never biases the landing.
struct FanInspectorReturn: Equatable {
    let openingRect: CGRect
    let restingRect: CGRect
    let start: CGFloat

    struct Frame {
        let travel: CGFloat
        let paper: CGFloat
        let header: CGFloat
        let content: CGFloat
        let depth: CGFloat

        /// A one-line inspector can be shorter than its card. Allow the paper
        /// to grow taller without stretching its text, icons or preview. Blend
        /// in the correction so interrupting an in-flight opening cannot jump.
        func inkScaleY(for shell: InspectorShellTransform) -> CGFloat {
            guard shell.scaleY > shell.scaleX, shell.scaleX > 0 else { return 1 }
            let correction = shell.scaleX / shell.scaleY
            return 1 + (correction - 1) * PaperMotion.smooth(travel / 0.25)
        }
    }

    // Match pageSwitch's 240 ms cubic Bézier (0.22, 1, 0.36, 1) on the
    // inspector clock, including a reversal before the background settles.
    static func openingDepth(_ progress: CGFloat) -> CGFloat {
        let p = PaperMotion.unit(progress * ClipFlowMotion.inspectorOpen / 0.24)
        guard p > 0 && p < 1 else { return p }
        var t = p
        for _ in 0..<4 {
            let x = t * (0.66 + t * (-0.24 + 0.58 * t))
            let slope = 0.66 + t * (-0.48 + 1.74 * t)
            t = PaperMotion.unit(t - (x - p) / slope)
        }
        return PaperMotion.release(t)
    }

    func frame(at progress: CGFloat, reduced: Bool) -> Frame {
        let p = PaperMotion.unit(progress)
        let t = start > 0 ? PaperMotion.unit(1 - p / start) : 1
        func fade(_ from: CGFloat, _ to: CGFloat) -> CGFloat {
            1 - PaperMotion.smooth((t - from) / (to - from))
        }
        if reduced {
            let ink = start * fade(0.12, 0.58)
            return Frame(travel: 0, paper: start * fade(0.43, 1), header: ink, content: ink, depth: p)
        }
        let opening = InspectorMotionValues.resolve(progress: start, reduceMotion: false, reduceTransparency: false)
        // Start moving on the first frame. Decelerate to zero before handoff.
        let remaining = 1 - t
        let travel = 1 - remaining * remaining * remaining * (1 + 2 * t)
        // Start uncovering the card as the detail ink fades. Avoid a blank
        // sheet between the two layouts, then let the real card finish alone.
        return Frame(travel: travel, paper: min(1, start / 0.10) * fade(0.485, 0.785),
                     header: opening.chromeOpacity * fade(0.37, 0.59),
                     content: opening.contentOpacity * fade(0.36, 0.59),
                     depth: Self.openingDepth(start) * fade(0.04, 0.88))
    }

    func transform(for frame: Frame, destination: CGRect, reduced: Bool) -> InspectorShellTransform {
        guard !reduced else { return .identity }
        let from = InspectorShellTransform.resolve(progress: start, sourceRectInWindow: openingRect,
            destinationRectInWindow: destination, reduceMotion: false)
        let to = InspectorShellTransform.resolve(progress: 0, sourceRectInWindow: restingRect,
            destinationRectInWindow: destination, reduceMotion: false)
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * frame.travel }
        return InspectorShellTransform(scaleX: mix(from.scaleX, to.scaleX), scaleY: mix(from.scaleY, to.scaleY),
            offset: CGSize(width: mix(from.offset.width, to.offset.width), height: mix(from.offset.height, to.offset.height)))
    }
}

/// Input stays disabled underneath the inspector. The fan's own fade handles
/// dimming, so restoring input cannot pop the control brightness on the last tick.
struct FanControlStyle: ButtonStyle {
    var available = true

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(available ? (configuration.isPressed ? 0.70 : 1) : 0.45)
    }
}

/// Only this modifier observes the inspector clock. The fan's search and card
/// model stay out of the per-frame path, with input blocked until completion.
struct FanInspectorBackground: ViewModifier {
    @ObservedObject var motion: InspectorMotionProgress
    let reduceMotion: Bool

    func body(content: Content) -> some View {
        let depth = motion.fanReturn?.frame(at: motion.value, reduced: reduceMotion).depth
            ?? (reduceMotion ? motion.value : FanInspectorReturn.openingDepth(motion.value))
        content
            // Dim the stack as one sheet. Fading each overlapping card
            // separately lets the lower cards' text bleed through the top one.
            .compositingGroup()
            .opacity(1 - 0.66 * Double(depth))
            .scaleEffect(reduceMotion ? 1 : 1 - 0.035 * depth)
    }
}
