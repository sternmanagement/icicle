import AppKit
import Combine
import EventKit
import UserNotifications

/// The next calendar event beside ❄ ("Bio in 12m"), a reminder shortly before it starts, and a Join item
/// when the event carries a video-call link.
final class NextMeeting: ObservableObject {
    static let shared = NextMeeting()

    @Published private(set) var event: EKEvent?
    @Published private(set) var authorization = EKEventStore.authorizationStatus(for: .event)

    var onTitleChange: ((String?) -> Void)?

    private let settings = AppSettings.shared
    private let store = EKEventStore()
    private var events: [EKEvent] = []
    private var ticker: Timer?
    private var alerted = Set<String>()
    private var cancellables = Set<AnyCancellable>()

    /// While an event is on, the next one takes over the title this close to its start.
    private static let handoverWindow: TimeInterval = 10 * 60
    private static let maxTitleLength = 20

    var hasAccess: Bool { authorization == .fullAccess }

    func start() {
        settings.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in DispatchQueue.main.async { self?.apply() } }
            .store(in: &cancellables)
        NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
            self?.reload()
        }
        // A new day, or waking up after hours asleep, means a different list of events.
        NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in self?.reload() }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.reload()
        }
        apply()
    }

    func requestAccess() {
        Task {
            _ = try? await store.requestFullAccessToEvents()
            await MainActor.run {
                self.authorization = EKEventStore.authorizationStatus(for: .event)
                self.reload()
            }
        }
    }

    private func apply() {
        authorization = EKEventStore.authorizationStatus(for: .event)
        if settings.meetingEnabled, hasAccess {
            if ticker == nil {
                let timer = Timer(timeInterval: 15, repeats: true) { [weak self] _ in self?.tick() }
                timer.tolerance = 2
                RunLoop.main.add(timer, forMode: .common)
                ticker = timer
                reload()
                return
            }
        } else {
            ticker?.invalidate()
            ticker = nil
            events = []
            event = nil
        }
        tick()
    }

    // MARK: - Events

    private func reload() {
        guard settings.meetingEnabled, hasAccess else { return }
        let now = Date()
        let predicate = store.predicateForEvents(withStart: now.addingTimeInterval(-12 * 3600),
                                                 end: now.addingTimeInterval(24 * 3600), calendars: nil)
        events = store.events(matching: predicate)
            .filter { !$0.isAllDay && $0.status != .canceled && !Self.declined($0) }
            .sorted { $0.startDate < $1.startDate }
        tick()
    }

    private static func declined(_ event: EKEvent) -> Bool {
        event.attendees?.contains { $0.isCurrentUser && $0.participantStatus == .declined } ?? false
    }

    private func tick() {
        let now = Date()
        event = Self.pick(from: events, now: now, window: settings.meetingShowWithin * 60)
        if settings.meetingEnabled, settings.meetingAlertMinutes > 0, let upcoming = events.first(where: { $0.startDate > now }) {
            alertIfDue(upcoming, now: now)
        }
        onTitleChange?(settings.meetingEnabled ? event.map { Self.title(for: $0, now: now) } : nil)
    }

    /// The event to show from a start-sorted list: the one on now, unless the next starts within the handover
    /// window; with nothing on, the next one if it starts within `window` seconds.
    static func pick(from events: [EKEvent], now: Date, window: TimeInterval) -> EKEvent? {
        let current = events.last { $0.startDate <= now && $0.endDate > now }
        if let upcoming = events.first(where: { $0.startDate > now }),
           upcoming.startDate.timeIntervalSince(now) <= (current == nil ? window : handoverWindow) {
            return upcoming
        }
        return current
    }

    static func title(for event: EKEvent, now: Date) -> String {
        let name = shortened(event.title ?? "Event")
        if event.startDate <= now {
            return "\(name) · \(duration(event.endDate.timeIntervalSince(now))) left"
        }
        let until = event.startDate.timeIntervalSince(now)
        return until < 60 ? "\(name) now" : "\(name) in \(duration(until))"
    }

    private static func shortened(_ title: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count <= maxTitleLength ? trimmed : String(trimmed.prefix(maxTitleLength - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }

    /// "12m", "1h 5m"; rounded up so a meeting never shows "0m" before it starts.
    private static func duration(_ seconds: TimeInterval) -> String {
        let minutes = max(1, Int((seconds / 60).rounded(.up)))
        if minutes < 60 { return "\(minutes)m" }
        return minutes % 60 == 0 ? "\(minutes / 60)h" : "\(minutes / 60)h \(minutes % 60)m"
    }

    // MARK: - Reminder

    private func alertIfDue(_ event: EKEvent, now: Date) {
        let lead = settings.meetingAlertMinutes * 60
        let until = event.startDate.timeIntervalSince(now)
        let key = "\(event.eventIdentifier ?? event.title ?? "")|\(event.startDate.timeIntervalSince1970)"
        // Only within a minute of the reminder time, so turning the feature on doesn't fire for a meeting half done.
        guard until <= lead, until > lead - 60 - 15, !alerted.contains(key) else { return }
        alerted.insert(key)
        NSSound(named: "Glass")?.play()
        guard Bundle.main.bundleIdentifier != nil else { return }
        let content = UNMutableNotificationContent()
        content.title = event.title ?? "Event"
        let minutes = Int((until / 60).rounded())
        var body = minutes <= 0 ? "Starting now" : "Starts in \(minutes) minute\(minutes == 1 ? "" : "s")"
        if let location = event.location, !location.isEmpty, Self.joinLink(for: event)?.absoluteString != location {
            body += " · \(location)"
        }
        content.body = body
        content.sound = nil // the chime above already played
        if let link = Self.joinLink(for: event) { content.userInfo = ["url": link.absoluteString] }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "meeting-\(key)", content: content, trigger: nil))
    }

    // MARK: - Join links

    private static let callHosts = ["zoom.us", "meet.google.com", "teams.microsoft.com", "teams.live.com", "webex.com",
                                    "facetime.apple.com", "whereby.com", "around.co", "discord.gg", "discord.com"]

    /// The first video-call link in the event's URL, location or notes.
    static func joinLink(for event: EKEvent) -> URL? {
        if let url = event.url, isCallLink(url) { return url }
        let text = [event.location, event.notes].compactMap { $0 }.joined(separator: "\n")
        guard !text.isEmpty, let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        return detector.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .compactMap(\.url)
            .first(where: isCallLink)
    }

    private static func isCallLink(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return callHosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    // MARK: - ❄ menu

    func menuItems() -> [NSMenuItem] {
        guard settings.meetingEnabled else { return [] }
        guard hasAccess else {
            return [ActionMenuItem("Allow Calendar Access…", symbol: "calendar.badge.exclamationmark") { [weak self] in
                self?.requestAccessOrOpenSettings()
            }]
        }
        guard let event else {
            let none = NSMenuItem(title: "No more meetings soon", action: nil, keyEquivalent: "")
            none.image = NSImage(systemSymbolName: "calendar", accessibilityDescription: nil)
            none.isEnabled = false
            return [none]
        }
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        let when = "\(formatter.string(from: event.startDate)) – \(formatter.string(from: event.endDate))"
        var items: [NSMenuItem] = [ActionMenuItem("\(event.title ?? "Event") · \(when)", symbol: "calendar") {
            NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Calendar.app"))
        }]
        if let link = Self.joinLink(for: event) {
            items.append(ActionMenuItem("Join Meeting", symbol: "video.fill") { NSWorkspace.shared.open(link) })
        }
        return items
    }

    /// Asks the first time; after a refusal macOS won't ask again, so open the Calendars privacy page instead.
    func requestAccessOrOpenSettings() {
        if authorization == .notDetermined {
            requestAccess()
        } else if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
            NSWorkspace.shared.open(url)
        }
    }
}
