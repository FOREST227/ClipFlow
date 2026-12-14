import AppKit
import SwiftUI

/// Dedicated observable hover state so pointer movement across the 5-card carousel
/// NEVER invalidates `QuickPastePanelView`, search filtering, or window monitors.
@MainActor
final class CarouselHoverState: ObservableObject {
    @Published var hoveredID: UUID?
}

/// Bridges `QuickPastePanelView` keyboard/menu commands to the live floating fan geometry
/// so detail inspection morphs directly out of (and back into) the exact source card.
@MainActor
final class QuickPasteFanProxy {
    weak var monitor: CarouselPointerMonitorView?
    #if DEBUG
    weak var motionProbe: PaperFanMotion?
    #endif
    var activeCardID: (() -> UUID?)?

    func sourceAnchor(for itemID: UUID) -> InspectorSourceAnchor? {
        guard let rect = monitor?.cardRectInWindow(for: itemID) else { return nil }
        return InspectorSourceAnchor(rectInWindow: rect, fanRestingRect: monitor?.restingCardRectInWindow())
    }
}

/// Dedicated continuous scroll progress model (`0.0 ... items.count - 1`).
/// Drives 1:1 finger tracking during MacBook trackpad swipes + velocity-continuous analytical
/// critically-damped spring settling at native display refresh rate (zero dead-pause, zero SwiftUI chord jump).
@MainActor
final class CarouselScrollModel: ObservableObject {
    @Published var progress: CGFloat = 0
    @Published var isInteracting = false

    private var velocity: CGFloat = 0 // cards per second
    private var lastDeltaTimestamp: TimeInterval = 0
    private var targetIndex: CGFloat?
    private var maxIndex: Int = 0
    private var settleCallback: ((Int) -> Void)?
    private let displayLink = DisplayLinkDriver()
    private var lastFrameTimestamp: TimeInterval = 0
    private var autoSnapWorkItem: DispatchWorkItem?
    private(set) var ignoringMomentumTail = false

    var nearestIndex: Int {
        Int(round(progress))
    }

    /// The selected ID can move during an in-flight spring, including back to its
    /// starting cell. Replacing the old completion prevents a stale wheel commit.
    func followSelection(index: Int, count: Int, immediate: Bool) {
        let target = min(max(0, index), max(0, count - 1))
        if immediate || abs(progress - CGFloat(target)) > 8 {
            jump(to: target)
            return
        }
        if targetIndex == CGFloat(target), settleCallback == nil { return }
        guard isInteracting || abs(progress - CGFloat(target)) > 0.001 else { return }
        ignoringMomentumTail = true
        animateTo(index: target, maxIndex: count - 1, reduceMotion: false)
    }

    func beginNewTouch() {
        ignoringMomentumTail = false
        stopSpring()
        cancelAutoSnap()
        velocity = 0
        lastDeltaTimestamp = 0
    }

    func jump(to index: Int) {
        ignoringMomentumTail = false
        stopSpring()
        cancelAutoSnap()
        isInteracting = false
        velocity = 0
        progress = CGFloat(index)
    }

    /// Immediately halts any in-flight trackpad momentum, pending auto-snap, or spring loop
    /// at the current visual position so a click mid-scroll locks onto the exact card under the pointer.
    func stopImmediately() {
        ignoringMomentumTail = true
        stopSpring()
        cancelAutoSnap()
        velocity = 0
        lastDeltaTimestamp = 0
        if isInteracting {
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                isInteracting = false
            }
        }
    }

    /// Continuous 1:1 fractional scrubbing (e.g. dragging the right-side Folio Time Dial).
    /// Updates `progress` smoothly at 120Hz without triggering discrete store broadcasts or spring snaps mid-drag.
    func scrub(to targetProgress: CGFloat, maxIndex: Int) {
        ignoringMomentumTail = false
        stopSpring()
        cancelAutoSnap()
        guard maxIndex > 0 else { return }

        let clamped = min(max(0, targetProgress), CGFloat(maxIndex))
        let now = ProcessInfo.processInfo.systemUptime
        if lastDeltaTimestamp > 0 {
            let dt = max(0.004, min(0.05, now - lastDeltaTimestamp))
            let instantVel = (clamped - progress) / CGFloat(dt)
            velocity = velocity * 0.55 + instantVel * 0.45
        } else {
            velocity = 0
        }
        lastDeltaTimestamp = now
        self.maxIndex = maxIndex
        isInteracting = true

        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            progress = clamped
        }
    }

    /// Settles a continuous scrub smoothly onto the nearest card with critically-damped spring physics.
    func finishScrub(maxIndex: Int, reduceMotion: Bool, onSettle: @escaping (Int) -> Void) {
        lastDeltaTimestamp = 0
        let target = min(max(0, Int(round(progress))), max(0, maxIndex))
        velocity = min(max(velocity, -5.0), 5.0)
        animateTo(index: target, maxIndex: maxIndex, reduceMotion: reduceMotion, preserveVelocity: true, onCommit: onSettle)
    }

    /// Smoothly glides from current `progress` (preserving existing velocity!) to `index` via
    /// an exact analytical critically-damped spring ticking at native refresh rate.
    func animateTo(index: Int, maxIndex: Int, reduceMotion: Bool, preserveVelocity: Bool = false, onCommit: ((Int) -> Void)? = nil) {
        cancelAutoSnap()
        let clamped = min(max(0, index), max(0, maxIndex))
        self.maxIndex = max(0, maxIndex)

        if reduceMotion {
            stopSpring()
            isInteracting = false
            velocity = 0
            progress = CGFloat(clamped)
            onCommit?(clamped)
            return
        }

        let target = CGFloat(clamped)
        if !displayLink.isRunning && abs(progress - target) < 0.001 && (!preserveVelocity || abs(velocity) < 0.02) {
            isInteracting = false
            velocity = 0
            progress = target
            onCommit?(clamped)
            return
        }

        if !preserveVelocity {
            // Keep existing spring velocity if interrupting an in-flight keyboard/wheel glide!
            if !displayLink.isRunning { velocity = 0 }
        }
        targetIndex = target
        settleCallback = onCommit
        isInteracting = true
        startSpringLoop()
    }

    /// Continuous 1:1 delta feed from precise trackpad gestures (including macOS momentum phase).
    func applyContinuousDelta(
        _ deltaCards: CGFloat,
        isMomentum: Bool,
        maxIndex: Int,
        reduceMotion: Bool,
        onSettle: @escaping (Int) -> Void
    ) {
        if isMomentum && ignoringMomentumTail { return }
        stopSpring()
        cancelAutoSnap()
        guard maxIndex > 0 else { return }

        let upper = CGFloat(maxIndex)
        let next = min(max(0, progress + deltaCards), upper)

        // Already resting at the top (0) or bottom (maxIndex) boundary and scrolling further past it:
        // stay completely still with zero twitching, zero rubber-band oscillation, and zero fast-preview flash.
        if abs(next - progress) < 0.0001 {
            if isMomentum {
                ignoringMomentumTail = true
            }
            velocity = 0
            if isInteracting {
                var tx = Transaction(animation: nil)
                tx.disablesAnimations = true
                withTransaction(tx) {
                    isInteracting = false
                }
            }
            return
        }

        let now = ProcessInfo.processInfo.systemUptime
        if lastDeltaTimestamp > 0 {
            let dt = max(0.004, min(0.05, now - lastDeltaTimestamp))
            let instantVel = (next - progress) / CGFloat(dt)
            // Exponentially smooth velocity estimate so handoff is noise-free
            velocity = velocity * 0.55 + instantVel * 0.45
        }
        lastDeltaTimestamp = now
        self.maxIndex = maxIndex
        isInteracting = true

        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            progress = next
        }

        let atBoundary = next <= 0.0001 || next >= upper - 0.0001
        if atBoundary && isMomentum {
            ignoringMomentumTail = true
            velocity = 0
            let settled = Int(round(next))
            withTransaction(transaction) {
                progress = CGFloat(settled)
                isInteracting = false
            }
            onSettle(settled)
            return
        }

        // Smooth early handoff during slow momentum tail so cards NEVER crawl to a dead stop before snapping.
        if isMomentum && abs(velocity) < 1.35 {
            ignoringMomentumTail = true
            handoffToSnap(maxIndex: maxIndex, reduceMotion: reduceMotion, onSettle: onSettle)
            return
        }

        scheduleAutoSnap(maxIndex: maxIndex, delay: 0.075, reduceMotion: reduceMotion, onSettle: onSettle)
    }

    func finishGesture(maxIndex: Int, reduceMotion: Bool, onSettle: @escaping (Int) -> Void) {
        guard !displayLink.isRunning else { return }
        ignoringMomentumTail = true
        handoffToSnap(maxIndex: maxIndex, reduceMotion: reduceMotion, onSettle: onSettle)
    }

    private func handoffToSnap(maxIndex: Int, reduceMotion: Bool, onSettle: @escaping (Int) -> Void) {
        // Project slightly along current travel direction so the snap never jolts backwards against your flick.
        let projection = min(max(velocity * 0.055, -0.32), 0.32)
        let target = min(max(0, Int(round(progress + projection))), max(0, maxIndex))
        // Clamp velocity slightly for gentle, weighted settling
        velocity = min(max(velocity, -6.5), 6.5)
        animateTo(index: target, maxIndex: maxIndex, reduceMotion: reduceMotion, preserveVelocity: true, onCommit: onSettle)
    }

    private func startSpringLoop() {
        guard !displayLink.isRunning else { return }
        lastFrameTimestamp = ProcessInfo.processInfo.systemUptime
        displayLink.start { [weak self] in
            self?.stepSpring()
        }
    }

    private func stepSpring() {
        guard let target = targetIndex else {
            stopSpring()
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        let dt = CGFloat(min(max(now - lastFrameTimestamp, 0.001), 0.033))
        lastFrameTimestamp = now

        // Exact analytical critically-damped spring (zero overshoot, unconditionally stable at any FPS)
        let (newDisp, newVel) = PaperMotion.springStep(distance: progress - target, velocity: velocity, dt: dt)

        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            progress = target + newDisp
        }
        velocity = newVel

        if abs(newDisp) < 0.006 && abs(newVel) < 0.08 {
            let finalIndex = Int(round(target))
            let callback = settleCallback
            stopSpring()
            withTransaction(transaction) {
                progress = target
                isInteracting = false
            }
            velocity = 0
            callback?(finalIndex)
        }
    }

    private func scheduleAutoSnap(maxIndex: Int, delay: TimeInterval, reduceMotion: Bool, onSettle: @escaping (Int) -> Void) {
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.finishGesture(maxIndex: maxIndex, reduceMotion: reduceMotion, onSettle: onSettle)
        }
        autoSnapWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func stopSpring() {
        displayLink.stop()
        targetIndex = nil
        settleCallback = nil
    }

    func cancelAutoSnap() {
        autoSnapWorkItem?.cancel()
        autoSnapWorkItem = nil
    }

    deinit {
        MainActor.assumeIsolated {
            displayLink.stop()
            autoSnapWorkItem?.cancel()
        }
    }
}

/// Shell-less 5-Card Floating Arc Carousel shown inside Quick Paste (`⌥V`).
/// - Continuous 1:1 trackpad scrolling + native inertia + smooth spring settle.
/// - Dynamic Focus Wave: whichever card is focused blooms into the upright Big Focus Card.
/// - Zero-blur per-frame cost: card chrome + soft shadow are baked into each Metal `.drawingGroup()` tile.
struct QuickPasteFanDeckView: View {
    let items: [ClipboardItem]
    @ObservedObject var store: ClipFlowStore
    @ObservedObject var selection: HistorySelection
    @ObservedObject var pasteStack: PasteStackState
    @ObservedObject var hoverState: CarouselHoverState
    var fanProxy: QuickPasteFanProxy? = nil
    let isSearchActive: Bool
    var isBlocked: Bool = false
    let onSelectCenter: (ClipboardItem) -> Void
    let onPaste: (ClipboardItem) -> Void
    var onPastePlain: ((ClipboardItem) -> Void)? = nil
    let onInspect: (ClipboardItem, InspectorSourceAnchor?) -> Void
    let onOpenLibrary: () -> Void
    let onToggleSearch: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var scrollModel = CarouselScrollModel()

    private var selectionIndex: Int {
        if let id = selection.itemID, let idx = items.firstIndex(where: { $0.id == id }) {
            return idx
        }
        return 0
    }

    private var activeCenterIndex: Int {
        guard !items.isEmpty else { return 0 }
        return min(max(0, scrollModel.nearestIndex), items.count - 1)
    }

    @StateObject private var paperMotion = PaperFanMotion()

    private var hoverOffset: CGFloat {
        guard !scrollModel.isInteracting, let hovered = hoverState.hoveredID,
              let i = items.firstIndex(where: { $0.id == hovered }) else { return 0 }
        return CGFloat(i) - scrollModel.progress
    }

    private struct WindowEntry: Identifiable {
        let index: Int
        let item: ClipboardItem
        var id: UUID { item.id }
    }

    /// A fourth neighbour stays beyond the 2.90 fade limit even at the half-step.
    /// The third neighbour is mounted before it can become visible.
    private var visibleEntries: [WindowEntry] {
        guard !items.isEmpty else { return [] }
        let anchor = activeCenterIndex
        let low = max(0, anchor - 3)
        let high = min(items.count - 1, anchor + 3)
        return (low...high).map { WindowEntry(index: $0, item: items[$0]) }
    }


    var body: some View {
        VStack(spacing: 10) {
            GeometryReader { proxy in
                let cardWidth: CGFloat = min(188, max(168, proxy.size.width * 0.30))
                let cardHeight: CGFloat = min(256, max(214, proxy.size.height - 46))
                let innerOffset = cardWidth * 0.665
                let outerOffset = cardWidth * 1.015
                let progress = scrollModel.progress
                let focusOffset = scrollModel.isInteracting ? 0 : paperMotion.focus
                let focusPos = progress + focusOffset
                let focusedIdx = Int(focusPos.rounded())
                let opening = paperMotion.opening

                ZStack {
                    ForEach(visibleEntries) { entry in
                        let slotDelta = CGFloat(entry.index) - progress
                        let absSlot = abs(slotDelta)
                        let focusDelta = CGFloat(entry.index) - focusPos
                        let focusDist = abs(focusDelta)
                        // Continuous focus bloom (0...1) so focus border & Paste pill glide in smoothly as card centers!
                        let focusEmphasis = Double(PaperMotion.smooth(1 - focusDist * 2.8))
                        let isInteractiveFocus = entry.index == focusedIdx && focusDist < 0.35

                        let pose = PaperFanPose(slot: slotDelta, focus: focusOffset, inner: innerOffset,
                                                outer: outerOffset, opening: opening, reduced: reduceMotion)
                        let cardVisibleOpacity = Self.interpolatedVisibility(absSlot: absSlot)
                        let zOrder = 60.0 - Double(focusDist) * 10.0

                        FloatingCarouselCard(
                            item: entry.item,
                            index: entry.index,
                            focusDist: focusDist,
                            focusEmphasis: focusEmphasis,
                            isInteractiveFocus: isInteractiveFocus,
                            isKeyboardTarget: selection.itemID == entry.item.id,
                            isQueued: pasteStack.contains(entry.item.id),
                            isRevealed: store.isRevealed(entry.item),
                            previewText: cardPreviewText(for: entry.item),
                            store: store,
                            width: cardWidth,
                            height: cardHeight,
                            onToggleQueue: {
                                toggleQueue(itemID: entry.item.id)
                            },
                            onTogglePin: {
                                togglePin(itemID: entry.item.id)
                            },
                            onPaste: { onPaste(entry.item) },
                            onPastePlain: {
                                if let onPastePlain {
                                    onPastePlain(entry.item)
                                } else {
                                    onPaste(entry.item)
                                }
                            },
                            onInspect: {
                                scrollModel.stopImmediately()
                                onInspect(entry.item, fanProxy?.sourceAnchor(for: entry.item.id))
                            },
                            onCopy: { _ = ClipFlowRuntime.shared.copyToClipboard(entry.item) }
                        )
                        .scaleEffect(pose.scale)
                        .rotationEffect(.degrees(pose.degrees), anchor: .bottom)
                        .opacity(cardVisibleOpacity)
                        .offset(x: pose.x, y: pose.y)
                        .zIndex(zOrder)
                        .allowsHitTesting(absSlot <= 2.35)
                        .accessibilityHidden(absSlot > 2.35)
                    }
                }
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .center)
                .background(
                    CarouselPointerMonitor(
                        fanProxy: fanProxy,
                        activeCardIDProvider: {
                            guard items.indices.contains(activeCenterIndex) else { return items.first?.id }
                            return items[activeCenterIndex].id
                        },
                        stageSize: proxy.size,
                        cardWidth: cardWidth,
                        cardHeight: cardHeight,
                        innerOffset: innerOffset,
                        outerOffset: outerOffset,
                        reduceMotion: reduceMotion,
                        opening: opening,
                        focusedSlotDelta: focusOffset,
                        focusedTargetID: isBlocked ? nil : (items.indices.contains(focusedIdx) ? items[focusedIdx].id : nil),
                        hoveredID: hoverState.hoveredID,
                        isInteracting: scrollModel.isInteracting,
                        isBlocked: isBlocked,
                        targets: isBlocked ? [] : visibleEntries.compactMap { entry in
                            let delta = CGFloat(entry.index) - progress
                            guard abs(delta) <= 2.35 else { return nil }
                            return CarouselHitTarget(id: entry.item.id, delta: delta)
                        },
                        onHoverChanged: { nextID in
                            guard !isBlocked, !scrollModel.isInteracting else { return }
                            if hoverState.hoveredID != nextID {
                                hoverState.hoveredID = nextID
                            }
                        },
                        onBrakeScroll: {
                            scrollModel.stopImmediately()
                        },
                        onPasteCard: { itemID, plainText in
                            scrollModel.stopImmediately()
                            guard let item = items.first(where: { $0.id == itemID }) else { return }
                            if plainText, let onPastePlain {
                                onPastePlain(item)
                            } else {
                                onPaste(item)
                            }
                        },
                        onToggleQueueCard: { itemID in
                            toggleQueue(itemID: itemID)
                        },
                        onTogglePinCard: { itemID in
                            togglePin(itemID: itemID)
                        },
                        onScrollBegan: {
                            scrollModel.beginNewTouch()
                        },
                        onContinuousScroll: { deltaPixels, isMomentum in
                            guard items.count > 1 else { return }
                            if hoverState.hoveredID != nil {
                                hoverState.hoveredID = nil
                            }
                            let deltaCards = -deltaPixels / (innerOffset * 0.92)
                            scrollModel.applyContinuousDelta(
                                deltaCards,
                                isMomentum: isMomentum,
                                maxIndex: items.count - 1,
                                reduceMotion: reduceMotion
                            ) { settled in
                                commitCenter(index: settled)
                            }
                        },
                        onScrollEnded: {
                            guard items.count > 1 else { return }
                            scrollModel.finishGesture(
                                maxIndex: items.count - 1,
                                reduceMotion: reduceMotion
                            ) { settled in
                                commitCenter(index: settled)
                            }
                        },
                        onDiscreteStep: { step in
                            stepCenter(by: step)
                        }
                    )
                )
            }

            floatingControlDock
        }
        .onAppear {
            scrollModel.jump(to: selectionIndex)
            #if DEBUG
            fanProxy?.motionProbe = paperMotion
            #endif
            paperMotion.present(reduced: reduceMotion)
            store.prewarmQuickPasteAssets(around: selectionIndex, limit: 10, in: items)
        }
        .onDisappear {
            paperMotion.stop()
            scrollModel.stopImmediately()
        }
        .onChangeBackward(of: hoverState.hoveredID) {
            paperMotion.target(hoverOffset, reduced: reduceMotion || scrollModel.isInteracting)
        }
        .onChangeBackward(of: reduceMotion) {
            paperMotion.target(hoverOffset, reduced: reduceMotion)
        }
        .onChangeBackward(of: scrollModel.isInteracting) {
            if scrollModel.isInteracting {
                hoverState.hoveredID = nil
                paperMotion.target(0, reduced: true)
            }
        }
        .onChangeBackward(of: activeCenterIndex) {
            store.prewarmQuickPasteAssets(around: activeCenterIndex, limit: 12, in: items)
        }
        .onChangeBackward(of: isBlocked) {
            if isBlocked {
                // The inspected wing becomes the new centre. Its old offset would
                // otherwise lift the next wing when the drawer closes.
                hoverState.hoveredID = nil
                paperMotion.target(0, reduced: true)
                scrollModel.jump(to: selectionIndex)
            } else {
                scrollModel.followSelection(index: selectionIndex, count: items.count, immediate: reduceMotion)
            }
        }
        .onChangeBackward(of: selectionIndex) {
            // Reordering a pinned item need not change the count. Keep the same
            // sheet under the inspector so there is no second glide after closing.
            scrollModel.followSelection(index: selectionIndex, count: items.count, immediate: isBlocked || reduceMotion)
        }
        .onReceive(selection.revealRequests) { id in
            guard !isBlocked, let index = items.firstIndex(where: { $0.id == id }) else { return }
            scrollModel.followSelection(index: index, count: items.count, immediate: reduceMotion)
        }
        .onChangeBackward(of: items.count) {
            hoverState.hoveredID = nil
            paperMotion.target(0, reduced: true)
            let clamped = min(max(0, selectionIndex), max(0, items.count - 1))
            scrollModel.jump(to: clamped)
        }
    }

    // MARK: - Smooth Continuous Interpolation Curves

    private static func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat {
        a + (b - a) * min(max(t, 0), 1)
    }

    static func interpolatedX(slotDelta d: CGFloat, inner: CGFloat, outer: CGFloat) -> CGFloat {
        let sign: CGFloat = d >= 0 ? 1 : -1
        let a = abs(d)
        if a <= 1 {
            return sign * lerp(0, inner, a)
        } else if a <= 2 {
            return sign * lerp(inner, outer, a - 1)
        } else {
            // Physically tuck cards beyond ±2 inward behind the solid ±2 wing card
            // so cards NEVER turn semi-transparent in open air while scrolling!
            return sign * lerp(outer, inner * 0.88, min(a - 2, 1))
        }
    }

    static func interpolatedY(focusDist d: CGFloat) -> CGFloat {
        if d <= 1 {
            return lerp(-10, 7, PaperMotion.smooth(d))
        } else if d <= 2 {
            return lerp(7, 24, d - 1)
        } else {
            return lerp(24, 32, min(d - 2, 1))
        }
    }

    static func interpolatedScale(focusDist d: CGFloat) -> CGFloat {
        if d <= 1 {
            return lerp(1.0, 0.90, d)
        } else if d <= 2 {
            return lerp(0.90, 0.83, d - 1)
        } else {
            return lerp(0.83, 0.70, min(d - 2, 1))
        }
    }

    static func interpolatedAngle(focusDelta d: CGFloat) -> Double {
        let sign: Double = d >= 0 ? 1 : -1
        let a = Double(abs(d))
        if a <= 1 {
            return sign * (5.8 * a)
        } else if a <= 2 {
            return sign * (5.8 + 4.8 * (a - 1))
        } else {
            return sign * (10.6 - 2.0 * min(a - 2, 1))
        }
    }

    static func interpolatedVisibility(absSlot d: CGFloat) -> Double {
        // Fade only the tucked leaf, outside the interactive range.
        1 - Double(PaperMotion.smooth((d - 2.35) / 0.55))
    }

    static func interpolatedContentOpacity(focusDist d: CGFloat) -> Double {
        if d <= 1 {
            return Double(lerp(1.0, 0.84, d))
        } else if d <= 2 {
            return Double(lerp(0.84, 0.70, d - 1))
        } else {
            return 0.62
        }
    }

    private func cardPreviewText(for item: ClipboardItem) -> String {
        guard !item.isImage else { return "" }
        if item.isSensitive && !store.isRevealed(item) {
            return ""
        }
        return String(store.displayFullText(for: item).prefix(320))
    }

    private func commitCenter(index: Int) {
        guard items.indices.contains(index) else { return }
        if selection.itemID != items[index].id {
            onSelectCenter(items[index])
        }
    }

    private func toggleQueue(itemID: UUID) {
        guard pasteStack.contains(itemID) || store.item(withID: itemID)?.needsExplicitReveal == false else { return }
        scrollModel.stopImmediately()
        withAnimation(reduceMotion ? nil : ClipFlowMotion.fade) {
            pasteStack.toggle(itemID)
        }
    }

    private func togglePin(itemID: UUID) {
        scrollModel.stopImmediately()
        hoverState.hoveredID = nil
        if let item = items.first(where: { $0.id == itemID }) {
            onSelectCenter(item)
        }
        withAnimation(reduceMotion ? nil : ClipFlowMotion.pinBounce) {
            store.togglePin(itemID)
        }
    }

    private func stepCenter(by delta: Int) {
        guard !items.isEmpty else { return }
        let base = scrollModel.isInteracting ? Int(round(scrollModel.progress)) : activeCenterIndex
        let next = min(max(0, base + delta), items.count - 1)
        guard next != base || scrollModel.isInteracting else { return }
        hoverState.hoveredID = nil
        scrollModel.animateTo(index: next, maxIndex: items.count - 1, reduceMotion: reduceMotion) { settled in
            commitCenter(index: settled)
        }
    }

    private var floatingControlDock: some View {
        HStack(spacing: 8) {
            FloatingDockIconButton(
                systemName: "magnifyingglass",
                isActive: isSearchActive,
                accessibilityLabel: "搜索剪贴记录",
                helpText: "搜索剪贴记录 (⌘F)",
                action: onToggleSearch
            )

            if items.count > 1 {
                floatingPagerPill
            }

            if items.indices.contains(activeCenterIndex) {
                let item = items[activeCenterIndex]
                Button {
                    scrollModel.jump(to: activeCenterIndex)
                    onInspect(item, fanProxy?.sourceAnchor(for: item.id))
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "space").accessibilityHidden(true)
                        Text("详情")
                    }
                    .font(.system(size: ClipFlowType.meta, weight: .medium))
                    .padding(.horizontal, 10).frame(height: 26)
                    .foregroundStyle(ClipFlowPalette.secondaryText(for: colorScheme))
                    .background(FolioTheme.folioPage(for: colorScheme), in: Capsule())
                    .overlay(Capsule().strokeBorder(FolioTheme.hairline(for: colorScheme), lineWidth: 1))
                    .shadow(color: .black.opacity(colorScheme == .dark ? 0.28 : 0.09), radius: 6, y: 2)
                    .contentShape(Capsule())
                }
                .buttonStyle(FanControlStyle())
                .help("查看当前卡片详情（空格）")
                .accessibilityLabel("查看第 \(activeCenterIndex + 1) 张卡片详情")
            }

            FloatingDockIconButton(
                systemName: "rectangle.stack",
                isActive: false,
                accessibilityLabel: "打开活页夹",
                helpText: "打开活页夹 (⌘L)",
                action: onOpenLibrary
            )
        }
        .frame(maxWidth: .infinity, alignment: .center)
    }

    private var floatingPagerPill: some View {
        let currentIdx = activeCenterIndex
        let dotCount = min(items.count, 9)
        let activeDot = items.count <= 7
            ? currentIdx
            : Int(round(Double(currentIdx) / Double(max(items.count - 1, 1)) * Double(dotCount - 1)))

        return HStack(spacing: 8) {
            Button {
                stepCenter(by: -1)
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: ClipFlowType.mono, weight: .semibold))
                    .foregroundStyle(currentIdx == 0 ? Color.secondary.opacity(0.35) : ClipFlowPalette.secondaryText(for: colorScheme))
                    .frame(width: 24, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(FanControlStyle(available: currentIdx > 0))
            .disabled(currentIdx == 0)
            .accessibilityLabel("上一张卡片")
            .help("上一张 (←)")

            HStack(spacing: 4) {
                ForEach(0..<dotCount, id: \.self) { dot in
                    Capsule()
                        .fill(dot == activeDot ? FolioTheme.sageAccent(for: colorScheme) : FolioTheme.strongHairline(for: colorScheme))
                        .frame(width: 3, height: 11)
                        .scaleEffect(y: dot == activeDot ? 1 : 0.42)
                        .opacity(dot == activeDot ? 1 : 0.68)
                }
            }
            .animation(reduceMotion ? nil : ClipFlowMotion.selection, value: activeDot)
            .accessibilityHidden(true)

            Text(String(format: "%02d / %02d", currentIdx + 1, items.count))
                .font(.system(size: ClipFlowType.mono, weight: .semibold, design: .monospaced))
                .foregroundStyle(ClipFlowPalette.secondaryText(for: colorScheme))
                .fixedSize()

            Button {
                stepCenter(by: 1)
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: ClipFlowType.mono, weight: .semibold))
                    .foregroundStyle(currentIdx >= items.count - 1 ? Color.secondary.opacity(0.35) : ClipFlowPalette.secondaryText(for: colorScheme))
                    .frame(width: 24, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(FanControlStyle(available: currentIdx < items.count - 1))
            .disabled(currentIdx >= items.count - 1)
            .accessibilityLabel("下一张卡片")
            .help("下一张 (→)")
        }
        .padding(.horizontal, 10)
        .frame(height: 26)
        .background(
            Capsule(style: .continuous)
                .fill(FolioTheme.folioPage(for: colorScheme).opacity(colorScheme == .dark ? 0.92 : 0.95))
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(FolioTheme.hairline(for: colorScheme), lineWidth: 1)
        )
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.28 : 0.09), radius: 6, y: 2)
    }
}

/// Use a short, standalone first line once, as a heading. Leave code and URLs intact.
struct PaperFanText: Equatable {
    let heading: String?
    let body: String

    init(text: String, kind: ClipboardKind) {
        if kind == .text, let newline = text.firstIndex(where: \.isNewline) {
            let first = text[..<newline].trimmingCharacters(in: .whitespaces)
            let rest = text[text.index(after: newline)...].drop(while: \.isNewline)
            let title = ClipboardCardSummary.readableLine(first[...], removeListMarker: false)
            if !title.isEmpty, title.count <= 18, !rest.isEmpty {
                heading = title
                if first.hasPrefix("#") && first != title && !rest.contains("```") {
                    body = rest.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map {
                        let bullet = $0.hasPrefix("- ") || $0.hasPrefix("* ")
                        let line = ClipboardCardSummary.readableLine($0, removeListMarker: bullet)
                        return bullet ? "• " + line : line
                    }.joined(separator: "\n")
                } else {
                    body = String(rest)
                }
                return
            }
        }
        heading = nil
        body = text
    }
}

// MARK: - Equatable Metal-Cached Card Tile (Baked ONCE on Mount, ZERO Re-Bakes During Scroll/Hover!)

private struct BakedCarouselCardShell: View, Equatable {
    let item: ClipboardItem
    let shortcutIndex: Int
    let isRevealed: Bool
    let previewText: String
    let width: CGFloat
    let height: CGFloat
    let colorScheme: ColorScheme
    let store: ClipFlowStore

    static let shadowPad: CGFloat = 14

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.item == rhs.item
            && lhs.shortcutIndex == rhs.shortcutIndex
            && lhs.isRevealed == rhs.isRevealed
            && lhs.previewText == rhs.previewText
            && lhs.width == rhs.width
            && lhs.height == rhs.height
            && lhs.colorScheme == rhs.colorScheme
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ClipFlowLayout.rowRadius, style: .continuous)
        let cardFill = FolioTheme.deckCardFill(depth: 0, for: colorScheme)

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                AppIconBadgeView(item: item, size: 16)
                Text(item.sourceApp)
                    .font(.system(size: ClipFlowType.meta, weight: .medium))
                    .foregroundStyle(ClipFlowPalette.secondaryText(for: colorScheme))
                    .lineLimit(1)
                if item.pinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: ClipFlowType.mono))
                        .foregroundStyle(ClipCategory.pinned.labelColor(for: colorScheme))
                }
                Spacer(minLength: 2)
                if shortcutIndex < 9 {
                    TactileKeycap(label: "⌘\(shortcutIndex + 1)")
                }
            }

            if item.isSensitive && !isRevealed {
                VStack(spacing: 9) {
                    Spacer(minLength: 0)
                    ZStack {
                        ForEach(0..<3, id: \.self) { layer in
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(FolioTheme.deckCardFill(depth: 2 - layer, for: colorScheme))
                                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(FolioTheme.hairline(for: colorScheme)))
                                .frame(width: 48, height: 34)
                                .rotationEffect(.degrees(Double(layer - 1) * 12))
                                .offset(x: CGFloat(layer - 1) * 6, y: CGFloat(layer - 1) * 2)
                        }
                        Image(systemName: "lock.fill").font(.system(size: 15, weight: .medium))
                            .foregroundStyle(FolioTheme.sageAccent(for: colorScheme))
                    }
                    .frame(height: 54)
                    Text("内容已隐藏").font(.system(size: 14, weight: .semibold))
                    Text(item.needsExplicitReveal ? "在活页夹中查看" : "敏感记录 · 仅存本机")
                        .font(.system(size: 11)).foregroundStyle(ClipFlowPalette.secondaryText(for: colorScheme))
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(FolioTheme.recessedWell(for: colorScheme).opacity(0.52), in: RoundedRectangle(cornerRadius: 10))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("受保护记录，内容已隐藏")
            } else if item.isImage {
                Text(item.imageDimensionText ?? item.kind.label)
                    .font(.system(size: 13, weight: .semibold)).lineLimit(1)
                ClipThumbnailView(
                    store: store,
                    item: item,
                    height: max(84, height - 118),
                    cornerRadius: 8,
                    expandsToContainer: false,
                    showsDimensionLabel: false,
                    contentMode: .fit,
                    insetPreview: false
                )
                .frame(width: max(70, width - 24), height: max(84, height - 118))
                .clipped()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            } else {
                let grid = SpreadsheetPreview.grid(for: item)
                let table = grid.map { $0.columnCount > 1 || $0.rows.count > 1 } ?? false
                let preview = PaperFanText(text: previewText, kind: item.kind)
                HStack(spacing: 6) {
                    Image(systemName: table ? "tablecells" : item.kind.symbolName)
                        .font(.system(size: 11, weight: .medium))
                    Text(table ? SpreadsheetPreview.tableLabel : item.kind.label)
                        .font(.system(size: ClipFlowType.meta, weight: .semibold))
                    Rectangle().frame(height: 0.75).opacity(0.27)
                }
                .foregroundStyle(item.kind.labelColor(for: colorScheme))
                .fixedSize(horizontal: false, vertical: true)
                if let grid, table {
                    SpreadsheetGridView(grid: grid, style: .inline)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .clipped()
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        if let title = preview.heading {
                            Text(title).font(.system(size: 14, weight: .semibold))
                                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        }
                        Text(preview.body)
                            .font(.system(size: item.kind == .code ? 11 : 12,
                                          weight: .regular,
                                          design: item.kind == .code ? .monospaced : .default))
                            .foregroundStyle(FolioTheme.paperInk)
                            .lineSpacing(4)
                            .lineLimit(9)
                            .multilineTextAlignment(.leading)
                    }
                    .padding(item.kind == .code ? 8 : 2)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(FolioTheme.paperWell(code: item.kind == .code, scheme: colorScheme),
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .clipped()
                }
            }

            // Reserve exact footer height inside the baked card shell
            Spacer().frame(height: 24)
        }
        .padding(12)
        .frame(width: width, height: height, alignment: .topLeading)
        .background(shape.fill(FolioTheme.paperWash(item.kind.tint)))
        .background(shape.fill(cardFill))
        .overlay(shape.strokeBorder(FolioTheme.hairline(for: colorScheme), lineWidth: 1))
        // Bake soft shadow ONCE inside the Metal texture -> zero per-frame blur cost at 120Hz!
        .shadow(
            color: .black.opacity(colorScheme == .dark ? 0.34 : 0.13),
            radius: 8,
            y: 4
        )
        .padding(Self.shadowPad)
        .drawingGroup(opaque: false)
    }
}

// MARK: - Individual Floating Card (Baked Metal Shell + GPU Tint/Border + Live Interactive Footer)

private struct FloatingCarouselCard: View {
    static let footerHorizontalPadding: CGFloat = 12
    static let footerBottomPadding: CGFloat = 12
    static let actionButtonHeight: CGFloat = 24
    static let pinButtonWidth: CGFloat = 24
    static let queueButtonWidth: CGFloat = 24
    static let pasteButtonWidth: CGFloat = 48
    static let actionSpacing: CGFloat = 4

    let item: ClipboardItem
    let index: Int
    let focusDist: CGFloat
    let focusEmphasis: Double
    let isInteractiveFocus: Bool
    let isKeyboardTarget: Bool
    let isQueued: Bool
    let isRevealed: Bool
    let previewText: String
    let store: ClipFlowStore
    let width: CGFloat
    let height: CGFloat
    let onToggleQueue: () -> Void
    let onTogglePin: () -> Void
    let onPaste: () -> Void
    let onPastePlain: () -> Void
    let onInspect: () -> Void
    let onCopy: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var canToggleQueue: Bool { isQueued || !item.needsExplicitReveal }

    @ViewBuilder var body: some View {
        if canToggleQueue {
            paper.accessibilityAction(named: isQueued ? "移出队列" : "加入队列", onToggleQueue)
        } else {
            paper
        }
    }

    @ViewBuilder private var paper: some View {
        let shape = RoundedRectangle(cornerRadius: ClipFlowLayout.rowRadius, style: .continuous)
        let accent = FolioTheme.primaryAccent(for: colorScheme)
        let depth = PaperMotion.smooth(focusDist / 2)
        let depthShade = Double(depth) * (colorScheme == .dark ? 0.24 : 0.095)
        let shade = colorScheme == .dark ? Color.black : Color(red: 0.34, green: 0.29, blue: 0.20)

        ZStack(alignment: .bottom) {
            // A soft contact ellipse rather than re-blurring a live text layer.
            Ellipse()
                .fill(RadialGradient(colors: [.black.opacity(colorScheme == .dark ? 0.32 : 0.14), .clear],
                                     center: .center, startRadius: 0, endRadius: width * 0.46))
                .frame(width: width, height: width)
                .scaleEffect(y: 0.095, anchor: .center)
                .frame(width: width, height: height)
                .offset(y: height / 2 + 4 * (1 - depth))
                .opacity(Double(1 - depth))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            BakedCarouselCardShell(
                item: item,
                shortcutIndex: index,
                isRevealed: isRevealed,
                previewText: previewText,
                width: width,
                height: height,
                colorScheme: colorScheme,
                store: store
            )
            .equatable()
            .frame(width: width, height: height)

            // Lightweight GPU depth tint + continuous focus border bloom (zero pop!)
            shape
                .fill(LinearGradient(colors: [shade.opacity(depthShade * 0.35), shade.opacity(depthShade)],
                                     startPoint: .top, endPoint: .bottom))
                .overlay(shape.strokeBorder(FolioTheme.paperEdge(for: colorScheme), lineWidth: 0.8))
                .frame(width: width, height: height)
                .allowsHitTesting(false)

            shape
                .strokeBorder(accent.opacity(0.82), lineWidth: 1.2)
                .frame(width: width, height: height)
                .opacity(focusEmphasis)
                .allowsHitTesting(false)

            // Interactive Card Footer overlaid cleanly on bottom 24pt slot
            HStack(spacing: 5) {
                if item.autoExpire && item.expiresAt != nil {
                    ExpiryCountdownRing(item: item, compact: true)
                } else {
                    Text(item.timeLabel)
                        .font(.system(size: ClipFlowType.mono, design: .monospaced))
                        .foregroundStyle(ClipFlowPalette.secondaryText(for: colorScheme))
                        .lineLimit(1)
                }

                Spacer(minLength: 2)

                HStack(spacing: Self.actionSpacing) {
                    Button(action: onTogglePin) {
                        Image(systemName: item.pinned ? "pin.fill" : "pin")
                            .rotationEffect(.degrees(reduceMotion || item.pinned ? 0 : -18))
                            .offset(y: reduceMotion || !item.pinned ? 0 : 1)
                            .animation(reduceMotion ? nil : ClipFlowMotion.pinBounce, value: item.pinned)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(item.pinned ? ClipCategory.pinned.labelColor(for: colorScheme) : Color.primary.opacity(0.80))
                            .frame(width: Self.pinButtonWidth, height: Self.actionButtonHeight)
                            .background(
                                item.pinned
                                    ? ClipCategory.pinned.tint.opacity(0.14)
                                    : .clear,
                                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(FanControlStyle())
                    .help(item.pinned ? "取消置顶" : "置顶卡片")
                    .accessibilityLabel(item.pinned ? "取消置顶" : "置顶卡片")

                    Button(action: onToggleQueue) {
                        Image(systemName: isQueued ? "text.badge.checkmark" : "text.badge.plus")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(isQueued ? FolioTheme.sageAccent(for: colorScheme) : Color.primary.opacity(0.80))
                            .frame(width: Self.queueButtonWidth, height: Self.actionButtonHeight)
                            .background(
                                isQueued
                                    ? FolioTheme.sageAccent(for: colorScheme).opacity(0.14)
                                    : .clear,
                                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(FanControlStyle(available: canToggleQueue))
                    .disabled(!canToggleQueue)
                    .help(isQueued ? "移出顺序粘贴" : (item.needsExplicitReveal ? "显示内容后可入队" : "加入顺序粘贴"))

                    Button(action: onPaste) {
                        HStack(spacing: 2) {
                            Text(item.needsExplicitReveal ? "查看" : "粘贴")
                            if isKeyboardTarget {
                                Image(systemName: "return").font(.system(size: 9, weight: .semibold))
                            }
                        }
                        .font(.system(size: ClipFlowType.meta, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: Self.pasteButtonWidth, height: Self.actionButtonHeight)
                        .background(accent, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(FanControlStyle())
                }
                .opacity(focusEmphasis)
                .allowsHitTesting(isInteractiveFocus)
            }
            .padding(.horizontal, Self.footerHorizontalPadding)
            .padding(.bottom, Self.footerBottomPadding)
            .frame(width: width)
        }
        .frame(width: width, height: height)
        .contentShape(shape)
        .onTapGesture { onPaste() }
        .contextMenu {
            Button(item.needsExplicitReveal ? "在活页夹中查看" : "粘贴") { onPaste() }
            if PlainTextPaste.canPasteAsPlainText(item) {
                Button(PlainTextPaste.pasteTitle) { onPastePlain() }
            }
            Button("查看详情 (空格)") { onInspect() }
            Button(item.pinned ? "取消置顶" : "置顶卡片") { onTogglePin() }
            if !item.needsExplicitReveal { Button("复制") { onCopy() } }
            if canToggleQueue {
                Button(isQueued ? "移出顺序粘贴" : "加入顺序粘贴") { onToggleQueue() }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.sourceApp)，\(item.isSensitive && !isRevealed ? "受保护记录" : item.title)，第 \(index + 1) 张")
        .accessibilityAction(named: item.pinned ? "取消置顶" : "置顶", onTogglePin)
        .accessibilityAction(named: "查看详情", onInspect)
    }
}

private struct FloatingDockIconButton: View {
    let systemName: String
    let isActive: Bool
    let accessibilityLabel: String
    let helpText: String
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        let accent = FolioTheme.primaryAccent(for: colorScheme)
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: ClipFlowType.meta, weight: .semibold))
                .foregroundStyle(isActive ? .white : (isHovered ? Color.primary : ClipFlowPalette.secondaryText(for: colorScheme)))
                .frame(width: 26, height: 26)
                .background(
                    Circle()
                        .fill(
                            isActive
                                ? accent
                                : FolioTheme.folioPage(for: colorScheme).opacity(colorScheme == .dark ? 0.92 : 0.96)
                        )
                )
                .overlay(
                    Circle()
                        .strokeBorder(
                            isActive ? accent : (isHovered ? FolioTheme.strongHairline(for: colorScheme) : FolioTheme.hairline(for: colorScheme)),
                            lineWidth: 1
                        )
                )
                .shadow(color: .black.opacity(colorScheme == .dark ? 0.28 : 0.09), radius: 6, y: 2)
                .offset(y: reduceMotion ? 0 : (isHovered ? -1 : 0))
                .contentShape(Circle())
                .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: isHovered)
        }
        .buttonStyle(FanControlStyle())
        .onHover { isHovered = $0 }
        .help(helpText)
        .accessibilityLabel(accessibilityLabel)
    }
}

// MARK: - Global-Coordinate Hover Hit-Testing + Continuous Trackpad/Wheel Scroll Driver

struct CarouselHitTarget: Equatable {
    let id: UUID
    let delta: CGFloat
}

private enum CarouselCardHitAction {
    case paste
    case toggleQueue
    case togglePin
}

private struct CarouselCardHitResult {
    let id: UUID
    let action: CarouselCardHitAction
}

private struct CarouselPointerMonitor: NSViewRepresentable {
    var fanProxy: QuickPasteFanProxy? = nil
    var activeCardIDProvider: (() -> UUID?)? = nil
    let stageSize: CGSize
    let cardWidth: CGFloat
    let cardHeight: CGFloat
    let innerOffset: CGFloat
    let outerOffset: CGFloat
    let reduceMotion: Bool
    let opening: CGFloat
    let focusedSlotDelta: CGFloat
    let focusedTargetID: UUID?
    let hoveredID: UUID?
    let isInteracting: Bool
    let isBlocked: Bool
    let targets: [CarouselHitTarget]
    let onHoverChanged: (UUID?) -> Void
    let onBrakeScroll: () -> Void
    let onPasteCard: (UUID, Bool) -> Void
    let onToggleQueueCard: (UUID) -> Void
    let onTogglePinCard: (UUID) -> Void
    let onScrollBegan: () -> Void
    let onContinuousScroll: (CGFloat, Bool) -> Void
    let onScrollEnded: () -> Void
    let onDiscreteStep: (Int) -> Void

    func makeNSView(context: Context) -> CarouselPointerMonitorView {
        let view = CarouselPointerMonitorView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: CarouselPointerMonitorView, context: Context) {
        let wasInteracting = view.isInteracting
        fanProxy?.monitor = view
        fanProxy?.activeCardID = activeCardIDProvider
        view.stageSize = stageSize
        view.cardWidth = cardWidth
        view.cardHeight = cardHeight
        view.innerOffset = innerOffset
        view.outerOffset = outerOffset
        view.reduceMotion = reduceMotion
        view.opening = opening
        view.focusedSlotDelta = focusedSlotDelta
        view.focusedTargetID = focusedTargetID
        view.currentHoveredID = hoveredID
        view.isInteracting = isInteracting
        view.isBlocked = isBlocked
        view.targets = targets
        view.onHoverChanged = onHoverChanged
        view.onBrakeScroll = onBrakeScroll
        view.onPasteCard = onPasteCard
        view.onToggleQueueCard = onToggleQueueCard
        view.onTogglePinCard = onTogglePinCard
        view.onScrollBegan = onScrollBegan
        view.onContinuousScroll = onContinuousScroll
        view.onScrollEnded = onScrollEnded
        view.onDiscreteStep = onDiscreteStep
        if wasInteracting && !isInteracting && !isBlocked {
            view.evaluatePointerLocationIfVisible()
        }
    }

    static func dismantleNSView(_ view: CarouselPointerMonitorView, coordinator: ()) {
        view.stop()
    }
}

@MainActor
final class CarouselPointerMonitorView: NSView {
    var stageSize: CGSize = .zero
    var cardWidth: CGFloat = 188
    var cardHeight: CGFloat = 256
    var innerOffset: CGFloat = 118
    var outerOffset: CGFloat = 195
    var reduceMotion = false
    var opening: CGFloat = 1
    var focusedSlotDelta: CGFloat = 0
    var focusedTargetID: UUID?
    var currentHoveredID: UUID?
    var isInteracting = false
    var isBlocked = false {
        didSet {
            if isBlocked {
                pendingExitWork?.cancel()
                pendingExitWork = nil
                swallowingMouseUp = false
            }
        }
    }
    var targets: [CarouselHitTarget] = []
    var onHoverChanged: (UUID?) -> Void = { _ in }
    var onBrakeScroll: () -> Void = {}
    var onPasteCard: (UUID, Bool) -> Void = { _, _ in }
    var onToggleQueueCard: (UUID) -> Void = { _ in }
    var onTogglePinCard: (UUID) -> Void = { _ in }
    var onScrollBegan: () -> Void = {}
    var onContinuousScroll: (CGFloat, Bool) -> Void = { _, _ in }
    var onScrollEnded: () -> Void = {}
    var onDiscreteStep: (Int) -> Void = { _ in }

    private var eventMonitor: Any?
    private var trackingArea: NSTrackingArea?
    private var pendingExitWork: DispatchWorkItem?
    private var lastDiscreteTime: TimeInterval = 0
    private var swallowingMouseUp = false

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        scheduleExitClear()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stop()
        guard let window else { return }
        window.acceptsMouseMovedEvents = true
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .mouseMoved, .leftMouseDown, .leftMouseUp]) { [weak self] event in
            guard let self else { return event }
            switch event.type {
            case .mouseMoved:
                self.evaluatePointerLocation()
                return event
            case .leftMouseDown:
                self.swallowingMouseUp = false
                return self.handleLeftMouseDown(event) ? nil : event
            case .leftMouseUp:
                if self.swallowingMouseUp {
                    self.swallowingMouseUp = false
                    return nil
                }
                return event
            case .scrollWheel:
                return self.handleScroll(event) ? nil : event
            default:
                return event
            }
        }
    }

    func evaluatePointerLocationIfVisible() {
        evaluatePointerLocation()
    }

    private func evaluatePointerLocation() {
        guard !isBlocked, !isInteracting, let window, window.isVisible, !isHiddenOrHasHiddenAncestor else { return }

        let windowPoint = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        let local = convert(windowPoint, from: nil)
        guard bounds.contains(local) else {
            scheduleExitClear()
            return
        }

        let point = CGPoint(x: local.x, y: bounds.height - local.y)
        if let hit = hitTestCardDetail(at: point) {
            pendingExitWork?.cancel()
            pendingExitWork = nil
            if hit.id != currentHoveredID {
                onHoverChanged(hit.id)
            }
        } else {
            scheduleExitClear()
        }
    }

    /// Deterministic AppKit card click routing: works identically whether cards are stationary,
    /// mid-hover-bloom, or actively scrolling/settling at 120Hz (never falls through to backdrop dismiss).
    @discardableResult
    func handleLeftMouseDown(_ event: NSEvent) -> Bool {
        guard !isBlocked,
              let window,
              window.isVisible,
              event.windowNumber == window.windowNumber,
              !isHiddenOrHasHiddenAncestor,
              !event.modifierFlags.contains(.control) else {
            return false
        }

        let local = convert(event.locationInWindow, from: nil)
        guard bounds.contains(local) else { return false }

        let point = CGPoint(x: local.x, y: bounds.height - local.y)
        guard let hit = hitTestCardDetail(at: point, extraPadding: isInteracting ? 6 : 4) else {
            return false
        }

        swallowingMouseUp = true
        onBrakeScroll()
        switch hit.action {
        case .toggleQueue:
            onToggleQueueCard(hit.id)
        case .togglePin:
            onTogglePinCard(hit.id)
        case .paste:
            onPasteCard(hit.id, PlainTextPaste.isPlainTextClick(event.modifierFlags))
        }
        return true
    }

    /// Returns the card's current visual bounding rect in AppKit bottom-up window coordinates,
    /// anchoring `HUDInspectorOverlay`'s expand/collapse morph directly onto the source card.
    func cardRectInWindow(for itemID: UUID) -> CGRect? {
        let target = targets.first(where: { $0.id == itemID })
            ?? CarouselHitTarget(id: itemID, delta: 0)
        return cardRectInWindow(pose: pose(target))
    }

    func restingCardRectInWindow() -> CGRect? {
        cardRectInWindow(pose: PaperFanPose(slot: 0, focus: 0, inner: innerOffset, outer: outerOffset,
                                            opening: 1, reduced: reduceMotion))
    }

    private func cardRectInWindow(pose: PaperFanPose) -> CGRect? {
        guard stageSize.width > 0, stageSize.height > 0, window != nil else { return nil }
        let card = CGRect(x: 0, y: 0, width: cardWidth, height: cardHeight)
        let visual = card.applying(pose.transform(stage: stageSize, card: card.size))
        let localRect = CGRect(x: visual.minX, y: bounds.height - visual.maxY,
                               width: visual.width, height: visual.height)
        let rect = convert(localRect, to: nil)
        guard !rect.isNull, rect.width > 1, rect.height > 1 else { return nil }
        return rect
    }

    private func scheduleExitClear() {
        guard currentHoveredID != nil, pendingExitWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingExitWork = nil
            self.onHoverChanged(nil)
        }
        pendingExitWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.035, execute: work)
    }

    private func hitTestCardDetail(at point: CGPoint, extraPadding: CGFloat = 3) -> CarouselCardHitResult? {
        guard stageSize.width > 0, stageSize.height > 0 else { return nil }
        let ordered = targets.sorted { lhs, rhs in
            let lhsDist = abs(lhs.delta - focusedSlotDelta)
            let rhsDist = abs(rhs.delta - focusedSlotDelta)
            if abs(lhsDist - rhsDist) > 0.0001 {
                return lhsDist < rhsDist
            }
            return lhs.delta > rhs.delta
        }
        for target in ordered {
            if let hit = evaluateHit(point, target: target, extraPadding: extraPadding) {
                return hit
            }
        }
        return nil
    }

    private func pose(_ target: CarouselHitTarget) -> PaperFanPose {
        PaperFanPose(slot: target.delta, focus: focusedSlotDelta, inner: innerOffset, outer: outerOffset,
                     opening: opening, reduced: reduceMotion)
    }

    private func evaluateHit(_ point: CGPoint, target: CarouselHitTarget, extraPadding: CGFloat) -> CarouselCardHitResult? {
        let projected = pose(target)
        let card = CGRect(x: 0, y: 0, width: cardWidth, height: cardHeight)
        let local = point.applying(projected.transform(stage: stageSize, card: card.size).inverted())
        let padding = extraPadding / projected.scale
        guard card.insetBy(dx: -padding, dy: -padding).contains(local) else { return nil }
        var action: CarouselCardHitAction = .paste
        if target.id == focusedTargetID && abs(target.delta - focusedSlotDelta) < 0.35 {
            let localX = local.x
            let localY = local.y
            let queueMaxX = cardWidth - FloatingCarouselCard.footerHorizontalPadding
                - FloatingCarouselCard.pasteButtonWidth - FloatingCarouselCard.actionSpacing
            let queueMinX = queueMaxX - FloatingCarouselCard.queueButtonWidth
            let pinMaxX = queueMinX - FloatingCarouselCard.actionSpacing
            let pinMinX = pinMaxX - FloatingCarouselCard.pinButtonWidth
            let buttonMaxY = cardHeight - FloatingCarouselCard.footerBottomPadding
            let buttonMinY = buttonMaxY - FloatingCarouselCard.actionButtonHeight
            let slop: CGFloat = 2
            if localY >= buttonMinY - slop && localY <= buttonMaxY + slop {
                if localX >= queueMinX - slop && localX <= queueMaxX + slop {
                    action = .toggleQueue
                } else if localX >= pinMinX - slop && localX <= pinMaxX + slop {
                    action = .togglePin
                }
            }
        }

        return CarouselCardHitResult(id: target.id, action: action)
    }

    @discardableResult
    func handleScroll(_ event: NSEvent) -> Bool {
        // Yield all wheel/trackpad events to the active card detail overlay (scrolling text/code, zooming images).
        guard !isBlocked, let window, window.isVisible, !isHiddenOrHasHiddenAncestor else { return false }

        let windowPoint = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        let localPoint = convert(windowPoint, from: nil)
        guard bounds.contains(localPoint) else { return false }

        // Discrete notched mouse wheel
        if !event.hasPreciseScrollingDeltas {
            let dominantDelta = abs(event.scrollingDeltaX) >= abs(event.scrollingDeltaY)
                ? event.scrollingDeltaX
                : event.scrollingDeltaY
            guard abs(dominantDelta) > 0.1 else { return false }
            let now = ProcessInfo.processInfo.systemUptime
            guard now - lastDiscreteTime >= 0.065 else { return true }
            lastDiscreteTime = now
            onDiscreteStep(dominantDelta < 0 ? 1 : -1)
            return true
        }

        // Precise trackpad / Magic Mouse: 1:1 continuous finger tracking + velocity-continuous spring handoff!
        if event.phase == .mayBegin || event.phase == .began {
            onScrollBegan()
        }

        if event.momentumPhase == .ended || event.phase == .cancelled {
            onScrollEnded()
            return true
        }

        let dominantDelta = abs(event.scrollingDeltaX) >= abs(event.scrollingDeltaY)
            ? event.scrollingDeltaX
            : event.scrollingDeltaY
        let isMomentum = event.momentumPhase != []

        if abs(dominantDelta) > 0.05 {
            let gain: CGFloat = isMomentum ? 0.78 : 1.0
            onContinuousScroll(dominantDelta * gain, isMomentum)
            return true
        }

        if event.phase == .ended && !isMomentum {
            onScrollEnded()
            return true
        }

        return true
    }

    func stop() {
        pendingExitWork?.cancel()
        pendingExitWork = nil
        swallowingMouseUp = false
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        }
    }

    deinit {
        MainActor.assumeIsolated {
            stop()
        }
    }
}

// MARK: - Type-to-Search & Floating Shortcut Trigger (⌘F / ⌘L / Blind Typing)

struct FloatingQuickPasteKeyMonitor: NSViewRepresentable {
    let isSearchActive: Bool
    let isBlocked: Bool
    let onStartSearch: (String?) -> Void
    let onDismissSearch: () -> Void
    let onOpenLibrary: () -> Void

    func makeNSView(context: Context) -> FloatingQuickPasteKeyView {
        let view = FloatingQuickPasteKeyView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: FloatingQuickPasteKeyView, context: Context) {
        view.isSearchActive = isSearchActive
        view.isBlocked = isBlocked
        view.onStartSearch = onStartSearch
        view.onDismissSearch = onDismissSearch
        view.onOpenLibrary = onOpenLibrary
    }

    static func dismantleNSView(_ view: FloatingQuickPasteKeyView, coordinator: ()) {
        view.stop()
    }
}

@MainActor
final class FloatingQuickPasteKeyView: NSView {
    var isSearchActive = false
    var isBlocked = false
    var onStartSearch: (String?) -> Void = { _ in }
    var onDismissSearch: () -> Void = {}
    var onOpenLibrary: () -> Void = {}
    private var monitor: Any?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stop()
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handle(event) == true ? nil : event
        }
    }

    private func handle(_ event: NSEvent) -> Bool {
        guard !isBlocked, let window, window.isVisible, event.windowNumber == window.windowNumber,
              !isHiddenOrHasHiddenAncestor else { return false }

        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])

        if mods == .command, event.charactersIgnoringModifiers?.lowercased() == "f" {
            onStartSearch(nil)
            return true
        }
        if mods == .command, let ch = event.charactersIgnoringModifiers?.lowercased(), ch == "l" || ch == "o" {
            onOpenLibrary()
            return true
        }
        if event.keyCode == 53, isSearchActive {
            onDismissSearch()
            return true
        }

        guard !isSearchActive else { return false }
        let isEditing = window.firstResponder is NSTextView
        guard !isEditing else { return false }
        guard mods.isEmpty || mods == .shift else { return false }

        let reservedKeyCodes: Set<UInt16> = [36, 48, 49, 51, 53, 76, 117, 123, 124, 125, 126]
        guard !reservedKeyCodes.contains(event.keyCode) else { return false }

        guard let chars = event.characters, !chars.isEmpty,
              chars.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && $0.value < 0xF700 }) else {
            return false
        }

        onStartSearch(chars)
        return true
    }

    func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }

    deinit {
        MainActor.assumeIsolated {
            stop()
        }
    }
}
