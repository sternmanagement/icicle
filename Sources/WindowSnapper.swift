import AppKit
import ApplicationServices
import Combine

/// Windows 11-style snapping: drag a window to the top of the screen to get the Snap Layouts flyout,
/// or to a side/corner to snap it to a half/quarter. Moving other apps' windows requires Accessibility.
final class WindowSnapper {
    private let settings = AppSettings.shared
    private let flyout = SnapFlyoutPanel()
    private let preview = SnapPreviewPanel()

    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var trustTimer: Timer?
    private var dragWatchdog: Timer?
    private var cancellables = Set<AnyCancellable>()

    private var candidate: AXWindow?
    /// Frame at mouse-down, replaced whenever the window's size changes (e.g. a tiled window restoring
    /// its size as the drag starts), so the move check always compares same-sized frames.
    private var baselineFrame: CGRect?
    private var mouseDownLocation: NSPoint = .zero
    private var lookupRetries = 0
    private var lastSample: TimeInterval = 0
    private var isDraggingWindow = false
    private var target: CGRect?
    /// Bumped by every new mouse-down and snap; pending snap attempts from older generations stop.
    private var snapGeneration = 0

    private static let edgeMargin: CGFloat = 6
    private static let cornerSize: CGFloat = 120
    private static let flyoutStickyMargin: CGFloat = 48
    private static let sampleInterval: TimeInterval = 0.03
    private static let maxLookupRetries = 2
    private static let sizeTolerance: CGFloat = 2

    func start() {
        AXWindow.configureTimeout()
        settings.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.refresh() }
            .store(in: &cancellables)
        // Layout changes invalidate any drag in progress.
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .merge(with: NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.activeSpaceDidChangeNotification))
            .sink { [weak self] _ in self?.finishDrag() }
            .store(in: &cancellables)
        // Global monitors sometimes stop delivering after sleep.
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
            .sink { [weak self] _ in
                self?.removeMonitor()
                self?.refresh()
            }
            .store(in: &cancellables)
        refresh()
    }

    // MARK: - Public actions

    func snapFocusedWindow(to unit: CGRect) {
        guard AccessibilityAccess.isTrusted else {
            AccessibilityAccess.request()
            return
        }
        guard let window = AXWindow.focused(), window.isSnappable, let frame = window.cocoaFrame else {
            NSSound.beep()
            return
        }
        let center = NSPoint(x: frame.midX, y: frame.midY)
        guard let screen = screen(containing: center) ?? NSScreen.main else { return }
        applySnap(window, to: SnapLayout.frame(for: unit, in: screen, gap: settings.snapGap), after: 0)
    }

    // MARK: - Setup

    private var wantsDragMonitoring: Bool {
        settings.snapLayoutsEnabled || settings.edgeSnappingEnabled
    }

    private func refresh() {
        registerHotKeys()

        if wantsDragMonitoring, AccessibilityAccess.isTrusted {
            installMonitor()
            trustTimer?.invalidate()
            trustTimer = nil
        } else {
            removeMonitor()
            if wantsDragMonitoring, trustTimer == nil {
                // Pick up a permission grant without requiring a relaunch.
                trustTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
                    if AccessibilityAccess.isTrusted { self?.refresh() }
                }
            } else if !wantsDragMonitoring {
                trustTimer?.invalidate()
                trustTimer = nil
            }
        }
    }

    private func installMonitor() {
        if globalMonitor == nil {
            globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
                self?.handle(event)
            }
        }
        if localMonitor == nil {
            // Global monitors never see events for Icicle's own windows; without this, a release that
            // lands on one of our overlays would leave the drag running.
            localMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { [weak self] event in
                self?.handle(event)
                return event
            }
        }
    }

    private func removeMonitor() {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        globalMonitor = nil
        localMonitor = nil
        finishDrag()
    }

    private func registerHotKeys() {
        let center = HotKeyCenter.shared
        center.register(id: 10, combo: settings.snapLeftHotKey) { [weak self] in self?.snapFocusedWindow(to: SnapLayout.Zone.leftHalf) }
        center.register(id: 11, combo: settings.snapRightHotKey) { [weak self] in self?.snapFocusedWindow(to: SnapLayout.Zone.rightHalf) }
        center.register(id: 12, combo: settings.snapMaximizeHotKey) { [weak self] in self?.snapFocusedWindow(to: SnapLayout.Zone.full) }
    }

    // MARK: - Drag tracking

    private func handle(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            finishDrag()
            snapGeneration &+= 1
            mouseDownLocation = NSEvent.mouseLocation
            lookUpCandidate()

        case .leftMouseDragged:
            guard NSEvent.pressedMouseButtons & 1 != 0 else {
                // The release was missed; end the drag so the preview can't stay on screen.
                completeDrag()
                return
            }
            if isDraggingWindow {
                evaluate(NSEvent.mouseLocation)
                return
            }
            // AX reads can block on a busy app, so sample sparsely until the drag is recognised.
            let now = ProcessInfo.processInfo.systemUptime
            guard now - lastSample >= Self.sampleInterval else { return }
            lastSample = now

            if candidate == nil {
                // The lookup at mouse-down can fail while the app is busy; retry a couple of times.
                guard lookupRetries < Self.maxLookupRetries else { return }
                lookupRetries += 1
                lookUpCandidate()
                return
            }
            guard let window = candidate, let frame = window.cocoaFrame else { return }
            guard let base = baselineFrame else {
                baselineFrame = frame
                return
            }
            // A size change isn't a move (the window may be restoring its size as the drag starts):
            // re-baseline and keep watching. A real resize changes size on every sample, so it never qualifies.
            if abs(frame.width - base.width) > 1 || abs(frame.height - base.height) > 1 {
                baselineFrame = frame
                return
            }
            guard abs(frame.minX - base.minX) > 2 || abs(frame.minY - base.minY) > 2 else { return }
            isDraggingWindow = true
            startWatchdog()
            evaluate(NSEvent.mouseLocation)

        case .leftMouseUp:
            completeDrag()

        default:
            break
        }
    }

    /// Looks up the window under the mouse-down location and records its starting frame.
    private func lookUpCandidate() {
        if let window = AXWindow.at(mouseDownLocation), window.isSnappable {
            candidate = window
            baselineFrame = window.cocoaFrame
        }
    }

    /// Polls the button state while dragging, in case the mouse-up event never arrives.
    private func startWatchdog() {
        dragWatchdog?.invalidate()
        dragWatchdog = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            if NSEvent.pressedMouseButtons & 1 == 0 { self?.completeDrag() }
        }
        RunLoop.main.add(dragWatchdog!, forMode: .common)
    }

    /// Ends the drag, snapping the window first if a target is showing.
    private func completeDrag() {
        if isDraggingWindow, let window = candidate, let target {
            // Let the window server finish its own drag first, or it can overwrite our frame.
            applySnap(window, to: target, after: 0.05)
        }
        finishDrag()
    }

    private func finishDrag() {
        dragWatchdog?.invalidate()
        dragWatchdog = nil
        candidate = nil
        baselineFrame = nil
        lookupRetries = 0
        isDraggingWindow = false
        target = nil
        flyout.hide()
        preview.hide()
    }

    // MARK: - Applying snaps

    /// Sets the frame, then re-checks twice: apps can ignore or undo the first attempt while they're
    /// busy or animating. Gives up once the frame matches or the app has clamped the size.
    private func applySnap(_ window: AXWindow, to target: CGRect, after delay: TimeInterval) {
        snapGeneration &+= 1
        let generation = snapGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, generation == self.snapGeneration else { return }
            let result = window.setFrame(target)
            self.verifySnap(window, target: target, generation: generation, lastSize: result?.size, remaining: [0.1, 0.25])
        }
    }

    private func verifySnap(_ window: AXWindow, target: CGRect, generation: Int, lastSize: CGSize?, remaining: [TimeInterval]) {
        guard let delay = remaining.first else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, generation == self.snapGeneration, let actual = window.cocoaFrame else { return }
            let desired = self.placed(target, clampedTo: actual.size)
            let tolerance = Self.sizeTolerance
            let originOff = abs(actual.minX - desired.minX) > tolerance || abs(actual.minY - desired.minY) > tolerance
            let sizeOff = abs(actual.width - target.width) > tolerance || abs(actual.height - target.height) > tolerance
            // A size that's off but unchanged since the last attempt is the app's own min/max, not a miss.
            let sizeStillMoving = lastSize.map { abs(actual.width - $0.width) > tolerance || abs(actual.height - $0.height) > tolerance } ?? true
            guard originOff || (sizeOff && sizeStillMoving) else { return }

            let result = window.setFrame(CGRect(origin: desired.origin, size: target.size))
            self.verifySnap(window, target: target, generation: generation, lastSize: result?.size ?? actual.size, remaining: Array(remaining.dropFirst()))
        }
    }

    /// Where a window of `size` belongs for `target`: anchored to the side of the screen the zone is on
    /// (so a clamped right-half window stays right-aligned) and kept inside the visible frame.
    private func placed(_ target: CGRect, clampedTo size: CGSize) -> CGRect {
        guard let visible = (screen(containing: NSPoint(x: target.midX, y: target.midY)) ?? NSScreen.main)?.visibleFrame else {
            return CGRect(origin: target.origin, size: size)
        }
        func anchored(_ lo: CGFloat, _ hi: CGFloat, _ length: CGFloat, _ range: ClosedRange<CGFloat>) -> CGFloat {
            let mid = (lo + hi) / 2, rangeMid = (range.lowerBound + range.upperBound) / 2
            let start = abs(mid - rangeMid) <= 2 ? mid - length / 2 : mid > rangeMid ? hi - length : lo
            // Oversized windows keep their leading edge on screen.
            return max(range.lowerBound, min(start, range.upperBound - length))
        }
        let x = anchored(target.minX, target.maxX, size.width, visible.minX...max(visible.minX, visible.maxX))
        let y = anchored(target.minY, target.maxY, size.height, visible.minY...max(visible.minY, visible.maxY))
        return CGRect(origin: CGPoint(x: x, y: y), size: size)
    }

    // MARK: - Snap targets

    private func evaluate(_ point: NSPoint) {
        guard let screen = screen(containing: point) else {
            setTarget(nil, at: point)
            return
        }
        let gap = settings.snapGap

        if settings.snapLayoutsEnabled {
            let atTop = point.y >= screen.frame.maxY - topTriggerHeight(for: screen)

            if flyout.isVisible {
                if let zone = flyout.hitTest(point) {
                    flyout.highlight(zone)
                    let unit = SnapLayout.all[zone.layout].zones[zone.zone]
                    setTarget(SnapLayout.frame(for: unit, in: screen, gap: gap), at: point)
                    return
                }
                flyout.highlight(nil)
                let nearFlyout = flyout.frame.insetBy(dx: -Self.flyoutStickyMargin, dy: -Self.flyoutStickyMargin).contains(point)
                if nearFlyout || atTop {
                    setTarget(nil, at: point)
                    return
                }
                flyout.hide()
            } else if atTop {
                flyout.show(on: screen)
                setTarget(nil, at: point)
                return
            }
        }

        if settings.edgeSnappingEnabled, let unit = edgeZone(for: point, on: screen) {
            setTarget(SnapLayout.frame(for: unit, in: screen, gap: gap), at: point)
        } else {
            setTarget(nil, at: point)
        }
    }

    private func setTarget(_ rect: CGRect?, at point: NSPoint) {
        target = rect
        if let rect {
            preview.show(rect, growingFrom: point)
        } else {
            preview.hide()
        }
    }

    private func edgeZone(for p: NSPoint, on screen: NSScreen) -> CGRect? {
        let f = screen.frame
        let nearTop = p.y >= f.maxY - Self.cornerSize
        let nearBottom = p.y <= f.minY + Self.cornerSize

        if p.x <= f.minX + Self.edgeMargin, !hasNeighbor(of: screen, onLeft: true) {
            return nearTop ? SnapLayout.Zone.topLeft : nearBottom ? SnapLayout.Zone.bottomLeft : SnapLayout.Zone.leftHalf
        }
        if p.x >= f.maxX - Self.edgeMargin - 1, !hasNeighbor(of: screen, onLeft: false) {
            return nearTop ? SnapLayout.Zone.topRight : nearBottom ? SnapLayout.Zone.bottomRight : SnapLayout.Zone.rightHalf
        }
        if !settings.snapLayoutsEnabled, p.y >= f.maxY - topTriggerHeight(for: screen) {
            return SnapLayout.Zone.full
        }
        return nil
    }

    /// The menu bar strip; windows can't be dragged into it, but the cursor can.
    private func topTriggerHeight(for screen: NSScreen) -> CGFloat {
        max(Self.edgeMargin, screen.frame.maxY - screen.visibleFrame.maxY)
    }

    /// Edges shared with another display aren't snap edges — the cursor just crosses over.
    private func hasNeighbor(of screen: NSScreen, onLeft: Bool) -> Bool {
        let f = screen.frame
        return NSScreen.screens.contains { other in
            guard other != screen else { return false }
            let o = other.frame
            let touches = onLeft ? abs(o.maxX - f.minX) < 2 : abs(o.minX - f.maxX) < 2
            return touches && o.maxY > f.minY && o.minY < f.maxY
        }
    }

    /// The screen holding the point, or the nearest one when the pointer sits exactly on (or just past) an edge.
    private func screen(containing p: NSPoint) -> NSScreen? {
        let screens = NSScreen.screens
        // Half-open first so a point on a shared edge belongs to the screen it's entering; closed second
        // because the pointer clamps to maxX/maxY at the top and right of the desktop.
        if let s = screens.first(where: { p.x >= $0.frame.minX && p.x < $0.frame.maxX && p.y >= $0.frame.minY && p.y < $0.frame.maxY }) { return s }
        if let s = screens.first(where: { $0.frame.insetBy(dx: -1, dy: -1).contains(p) }) { return s }
        func distance(_ s: NSScreen) -> CGFloat {
            let dx = max(s.frame.minX - p.x, 0, p.x - s.frame.maxX)
            let dy = max(s.frame.minY - p.y, 0, p.y - s.frame.maxY)
            return dx * dx + dy * dy
        }
        return screens.min { distance($0) < distance($1) }
    }
}
