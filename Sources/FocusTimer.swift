import AppKit
import Combine
import UserNotifications

/// Pomodoro-style focus sessions: work, short break, repeat, with a long break every few rounds.
/// The countdown sits beside ❄; during focus the other windows can be dimmed and hidden icons tucked away.
final class FocusTimer: ObservableObject {
    static let shared = FocusTimer()

    enum Phase: String, Codable {
        case focus, shortBreak, longBreak

        var title: String {
            switch self {
            case .focus: return "Focus"
            case .shortBreak: return "Break"
            case .longBreak: return "Long Break"
            }
        }
    }

    private struct State: Codable {
        var phase: Phase
        /// When the phase ends; nil while paused.
        var end: Date?
        var pausedRemaining: TimeInterval?
    }

    @Published private var state: State?
    @Published private(set) var completedToday = 0
    /// Focus sessions finished since the last long break, kept while idle so the next break is the right length.
    private var round = 0 { didSet { defaults.set(round, forKey: Key.round) } }

    var onTitleChange: ((String?) -> Void)?
    var setDimmed: ((Bool) -> Void)?
    var hideMenuBarIcons: (() -> Void)?

    private let settings = AppSettings.shared
    private let defaults = UserDefaults.standard
    private var ticker: Timer?
    private var cancellables = Set<AnyCancellable>()

    var phase: Phase? { state?.phase }
    var isRunning: Bool { state?.end != nil }
    var isPaused: Bool { state != nil && state?.end == nil }

    func remaining(at now: Date = Date()) -> TimeInterval {
        guard let state else { return 0 }
        if let end = state.end { return max(0, end.timeIntervalSince(now)) }
        return state.pausedRemaining ?? 0
    }

    // MARK: - Lifecycle

    func start() {
        restore()
        settings.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in DispatchQueue.main.async { self?.settingsChanged() } }
            .store(in: &cancellables)
        settingsChanged()
    }

    private func settingsChanged() {
        HotKeyCenter.shared.register(id: 60, combo: settings.focusEnabled ? settings.focusHotKey : nil) { [weak self] in
            self?.hotKeyPressed()
        }
        if !settings.focusEnabled, state != nil { stop() }
        update()
    }

    // MARK: - Actions

    func startFocus() { begin(.focus) }
    func startBreak(long: Bool = false) { begin(long ? .longBreak : .shortBreak) }

    func togglePause() {
        guard var current = state else { return }
        if let end = current.end {
            current.pausedRemaining = max(0, end.timeIntervalSinceNow)
            current.end = nil
        } else {
            current.end = Date().addingTimeInterval(current.pausedRemaining ?? 0)
            current.pausedRemaining = nil
        }
        state = current
        save()
        update()
    }

    /// Ends the current phase early and moves on as if it had run out, minus the chime.
    func skip() { finishPhase(notify: false) }

    func stop() {
        state = nil
        save()
        update()
    }

    private func hotKeyPressed() {
        state == nil ? startFocus() : togglePause()
    }

    private func begin(_ phase: Phase) {
        guard settings.focusEnabled else { return }
        let minutes: Double
        switch phase {
        case .focus: minutes = settings.focusMinutes
        case .shortBreak: minutes = settings.breakMinutes
        case .longBreak: minutes = settings.longBreakMinutes
        }
        state = State(phase: phase, end: Date().addingTimeInterval(minutes * 60), pausedRemaining: nil)
        if phase == .focus, settings.focusHideIcons { hideMenuBarIcons?() }
        if Bundle.main.bundleIdentifier != nil {
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
        save()
        update()
    }

    private func finishPhase(notify: Bool) {
        guard let finished = state else { return }
        if finished.phase == .focus {
            round += 1
            if notify { bumpCompletedToday() } // skipped sessions still move toward the long break, but don't count
            let long = round % max(1, settings.focusRounds) == 0
            if long { round = 0 }
            if notify {
                alert(title: "Focus session done", body: long ? "Nice work. Time for a longer break." : "Time for a short break.")
            }
            if settings.focusAutoBreak {
                begin(long ? .longBreak : .shortBreak)
                return
            }
        } else if notify {
            alert(title: "Break's over", body: "Start another focus session from the ❄ menu when you're ready.")
        }
        state = nil
        save()
        update()
    }

    // MARK: - Ticking and display

    private func update() {
        let running = isRunning
        if running, ticker == nil {
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
            timer.tolerance = 0.1
            RunLoop.main.add(timer, forMode: .common)
            ticker = timer
        } else if !running {
            ticker?.invalidate()
            ticker = nil
        }
        setDimmed?(settings.focusEnabled && settings.focusDim && running && state?.phase == .focus)
        onTitleChange?(title())
    }

    private func tick() {
        if isRunning, remaining() <= 0 {
            finishPhase(notify: true)
        } else {
            onTitleChange?(title())
        }
    }

    private func title() -> String? {
        guard settings.focusEnabled, let state else { return nil }
        let time = formatDuration(remaining())
        if state.end == nil { return "Paused \(time)" }
        return state.phase == .focus ? "Focus \(time)" : "Break \(time)"
    }

    private func alert(title: String, body: String) {
        NSSound(named: "Glass")?.play()
        guard Bundle.main.bundleIdentifier != nil else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "focus-\(UUID())", content: content, trigger: nil))
    }

    // MARK: - ❄ menu

    func menuItem() -> NSMenuItem? {
        guard settings.focusEnabled else { return nil }
        let title: String
        if let state {
            title = "\(state.phase.title) · \(formatDuration(remaining()))\(state.end == nil ? " (paused)" : " left")"
        } else {
            title = "Focus"
        }
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: "target", accessibilityDescription: nil)
        item.submenu = submenu()
        return item
    }

    private func submenu() -> NSMenu {
        let menu = NSMenu()
        if let state {
            menu.addItem(ActionMenuItem(state.end == nil ? "Resume" : "Pause", symbol: state.end == nil ? "play.fill" : "pause.fill") { [weak self] in
                self?.togglePause()
            })
            menu.addItem(ActionMenuItem(state.phase == .focus ? "Skip to Break" : "End Break", symbol: "forward.end.fill") { [weak self] in
                self?.skip()
            })
            menu.addItem(ActionMenuItem("Stop", symbol: "stop.fill") { [weak self] in self?.stop() })
        } else {
            let start = ActionMenuItem("Start Focus · \(Int(settings.focusMinutes)) min", symbol: "play.fill") { [weak self] in
                self?.startFocus()
            }
            start.setShortcut(settings.focusHotKey)
            menu.addItem(start)
            menu.addItem(ActionMenuItem("Short Break · \(Int(settings.breakMinutes)) min", symbol: "cup.and.saucer") { [weak self] in
                self?.startBreak()
            })
            menu.addItem(ActionMenuItem("Long Break · \(Int(settings.longBreakMinutes)) min", symbol: "sofa") { [weak self] in
                self?.startBreak(long: true)
            })
        }
        menu.addItem(.separator())
        let count = NSMenuItem(title: "\(completedToday) session\(completedToday == 1 ? "" : "s") today", action: nil, keyEquivalent: "")
        count.isEnabled = false
        menu.addItem(count)
        return menu
    }

    // MARK: - Persistence

    private enum Key {
        static let state = "focusState"
        static let doneDay = "focusDoneDay"
        static let doneCount = "focusDoneCount"
        static let round = "focusRound"
    }

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private func restore() {
        let today = Self.dayFormatter.string(from: Date())
        completedToday = defaults.string(forKey: Key.doneDay) == today ? defaults.integer(forKey: Key.doneCount) : 0
        round = defaults.integer(forKey: Key.round)
        guard let data = defaults.data(forKey: Key.state), let saved = try? JSONDecoder().decode(State.self, from: data) else { return }
        // A phase that ran out while Icicle wasn't running just ends; there's no one to chime for.
        if let end = saved.end, end <= Date() {
            state = nil
            save()
        } else {
            state = saved
        }
    }

    private func save() {
        if let state, let data = try? JSONEncoder().encode(state) {
            defaults.set(data, forKey: Key.state)
        } else {
            defaults.removeObject(forKey: Key.state)
        }
    }

    private func bumpCompletedToday() {
        let today = Self.dayFormatter.string(from: Date())
        if defaults.string(forKey: Key.doneDay) != today { completedToday = 0 }
        completedToday += 1
        defaults.set(today, forKey: Key.doneDay)
        defaults.set(completedToday, forKey: Key.doneCount)
    }
}
