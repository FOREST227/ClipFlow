import Foundation

/// The physical slot and the visible label use the same pitch. When the window
/// gets shorter, show fewer neighbours so every visible label stays legible.
struct FolioDeckLayout {
    let rearCount: Int
    let frontCount: Int
    let rearStep: CGFloat = 24
    let frontStep: CGFloat = 28
    let lipHeight: CGFloat = 38
    let top: CGFloat
    let frontStart: CGFloat
    let visibleEdge: CGFloat

    init(height: CGFloat, count: Int, progress: CGFloat) {
        let last = CGFloat(max(0, count - 1))
        let selection = min(last, max(0, progress))
        // Reserve 244 pt for the active paper plus its top inset and the box lip.
        let labelBudget = max(0, height - 244 - 4 - lipHeight)
        let pairs = Int(min(4, max(1, labelBudget / (rearStep + frontStep))))
        rearCount = labelBudget >= 4 * (rearStep + frontStep) + rearStep ? 5 : pairs
        frontCount = pairs
        top = 4 + rearStep * min(CGFloat(rearCount), selection)
        let front = min(CGFloat(frontCount), last - selection)
        let lipTop = height - lipHeight
        // The final tab drops below the lip continuously as we reach the last card.
        frontStart = lipTop - frontStep * max(1, front)
        visibleEdge = lipTop - frontStep * front
    }

    func opacity(at slot: CGFloat) -> Double {
        let edge = CGFloat(slot < 0 ? frontCount : rearCount)
        return Double(1 - PaperMotion.smooth((abs(slot) - edge) / 0.8))
    }

    func isExposed(_ slot: CGFloat) -> Bool {
        slot >= -CGFloat(frontCount) - 0.35 && slot <= CGFloat(rearCount) + 0.35
    }
}
